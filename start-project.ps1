<#
.SYNOPSIS
    Single-click local startup script for CareerVelocity (Windows).
.DESCRIPTION
    Starts only CareerVelocity's local stack on loopback interfaces:
      1. PostgreSQL 18 (D:\CareerVelocity_DB) on 127.0.0.1:5434
      2. FastAPI AI Service (ai-service\.venv) on 127.0.0.1:8000
      3. Spring Boot Backend (local profile + backend\.env.local) on 127.0.0.1:8080
      4. React Vite Frontend (npm run dev) on localhost:5173

    - Resolves project paths relative to script location (supports spaces).
    - Detects port conflicts and avoids duplicate instances.
    - Never terminates unrelated services (AriQode, ParkShare, Postgres on 5432/5433).
    - Tracks only processes started by this launcher in .local-runtime\pids.json.
#>

[CmdletBinding()]
param(
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackendDir = Join-Path $ProjectRoot 'backend'
$FrontendDir = Join-Path $ProjectRoot 'frontend'
$AiDir = Join-Path $ProjectRoot 'ai-service'

$RuntimeDir = Join-Path $ProjectRoot '.local-runtime'
$LogDir = Join-Path $RuntimeDir 'logs'
$PidFile = Join-Path $RuntimeDir 'pids.json'

$PgBinDir = 'C:\Program Files\PostgreSQL\18\bin'
$PgCtlExe = Join-Path $PgBinDir 'pg_ctl.exe'
$PgIsReadyExe = Join-Path $PgBinDir 'pg_isready.exe'
$PgDataDir = 'D:\CareerVelocity_DB'
$PgPort = 5434
$AiPort = 8000
$BackendPort = 8080
$FrontendPort = 5173

$BackendEnvLocal = Join-Path $BackendDir '.env.local'
$BackendJar = Join-Path $BackendDir 'target\career-ready-backend-0.0.1-SNAPSHOT.jar'
$AiPython = Join-Path $AiDir '.venv\Scripts\python.exe'
$AiVenvDir = Join-Path $AiDir '.venv'

New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Get-ListeningPids([int]$Port) {
    $conns = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($null -eq $conns) { return @() }
    return @($conns | Select-Object -ExpandProperty OwningProcess -Unique | Where-Object { $_ -gt 0 })
}

function Get-ProcInfo([int]$ProcessId) {
    return Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
}

function Invoke-BoundedTool {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList,
        [string]$StdOutLog,
        [string]$StdErrLog,
        [int]$TimeoutSeconds = 30
    )

    $proc = Start-Process -FilePath $FilePath `
        -ArgumentList $ArgumentList `
        -RedirectStandardOutput $StdOutLog `
        -RedirectStandardError $StdErrLog `
        -WindowStyle Hidden `
        -PassThru
    $null = $proc.Handle

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not $proc.HasExited -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 250
    }

    if (-not $proc.HasExited) {
        throw "Timed out after $TimeoutSeconds seconds waiting for '$FilePath' to return."
    }

    $null = $proc.WaitForExit(1000)
    return [int]$proc.ExitCode
}

function Wait-PostgresReady {
    param(
        [int]$Port,
        [string]$Database = 'career_ready',
        [string]$Username = 'career_user',
        [int]$TimeoutSeconds = 20,
        [string]$LogDir
    )

    $readyOut = Join-Path $LogDir 'pg_isready.out.log'
    $readyErr = Join-Path $LogDir 'pg_isready.err.log'
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)

    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $PgIsReadyExe) {
            $code = Invoke-BoundedTool -FilePath $PgIsReadyExe `
                -ArgumentList @('-h', '127.0.0.1', '-p', "$Port", '-U', $Username, '-d', $Database) `
                -StdOutLog $readyOut `
                -StdErrLog $readyErr `
                -TimeoutSeconds 5
            if ($code -eq 0) {
                return $true
            }
        } else {
            $client = New-Object System.Net.Sockets.TcpClient
            try {
                $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
                if ($iar.AsyncWaitHandle.WaitOne(1000, $false) -and $client.Connected) {
                    $client.EndConnect($iar)
                    return $true
                }
            } catch {
            } finally {
                $client.Dispose()
            }
        }
        Start-Sleep -Milliseconds 500
    }

    throw "PostgreSQL on 127.0.0.1:$Port did not report ready within $TimeoutSeconds seconds."
}

function Load-DotEnvFile([string]$Path) {
    $vars = @{}
    foreach ($rawLine in Get-Content -LiteralPath $Path) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
        $idx = $line.IndexOf('=')
        if ($idx -le 0) { continue }
        $key = $line.Substring(0, $idx).Trim()
        $val = $line.Substring($idx + 1).Trim()
        if (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))) {
            $val = $val.Substring(1, $val.Length - 2)
        }
        $vars[$key] = $val
    }
    return $vars
}

function Start-ProcessWithScopedEnv {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        [hashtable]$EnvVars,
        [string]$StdOutLog,
        [string]$StdErrLog
    )

    $backup = @{}
    foreach ($k in $EnvVars.Keys) {
        $backup[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, $EnvVars[$k], 'Process')
    }

    try {
        $spawned = Start-Process -FilePath $FilePath `
            -ArgumentList $ArgumentList `
            -WorkingDirectory $WorkingDirectory `
            -RedirectStandardOutput $StdOutLog `
            -RedirectStandardError $StdErrLog `
            -WindowStyle Hidden `
            -PassThru
        $null = $spawned.Handle
        return $spawned
    } finally {
        foreach ($k in $backup.Keys) {
            [Environment]::SetEnvironmentVariable($k, $backup[$k], 'Process')
        }
    }
}

function Wait-HttpHealth {
    param(
        [string]$Name,
        [string]$Url,
        [int]$TimeoutSeconds,
        [System.Diagnostics.Process]$Process,
        [string]$StdErrLog,
        [string]$StdOutLog,
        [scriptblock]$ValidateBody
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if ($null -ne $Process -and $Process.HasExited) {
            Write-Host "ERROR: $Name exited prematurely with code $($Process.ExitCode)." -ForegroundColor Red
            if (Test-Path -LiteralPath $StdErrLog) {
                Write-Host "--- $Name stderr (last 20 lines) ---" -ForegroundColor Yellow
                Get-Content -LiteralPath $StdErrLog -Tail 20 | ForEach-Object { Write-Host $_ }
            }
            if (Test-Path -LiteralPath $StdOutLog) {
                Write-Host "--- $Name stdout (last 20 lines) ---" -ForegroundColor Yellow
                Get-Content -LiteralPath $StdOutLog -Tail 20 | ForEach-Object { Write-Host $_ }
            }
            throw "$Name failed to start."
        }

        try {
            $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
            if ($resp.StatusCode -eq 200) {
                if ($null -eq $ValidateBody -or (& $ValidateBody $resp.Content)) {
                    return $true
                }
            }
        } catch {
            # Service still starting
        }
        Start-Sleep -Seconds 1
    }

    throw "Timed out after $TimeoutSeconds seconds waiting for $Name at $Url."
}

function Read-ExistingTracking {
    if (-not (Test-Path -LiteralPath $PidFile)) { return $null }
    try {
        return Get-Content -LiteralPath $PidFile -Raw | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Save-Tracking($Data) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($PidFile, ($Data | ConvertTo-Json -Depth 5), $utf8NoBom)
}

Write-Host '=== Starting CareerVelocity (Local Offline Mode) ===' -ForegroundColor Cyan

# Pre-flight validation
if (-not (Test-Path -LiteralPath $BackendEnvLocal)) {
    Write-Host "ERROR: Missing $BackendEnvLocal. Run .\setup-local.ps1 first." -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $PgCtlExe)) {
    Write-Host "ERROR: PostgreSQL pg_ctl.exe not found at $PgCtlExe" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $PgDataDir)) {
    Write-Host "ERROR: CareerVelocity PostgreSQL data directory not found at $PgDataDir" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $BackendJar)) {
    Write-Host "ERROR: Compiled backend JAR not found at $BackendJar" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $AiPython)) {
    Write-Host "ERROR: AI service Python executable not found at $AiPython" -ForegroundColor Red
    exit 1
}
if (-not (Get-Command java -ErrorAction SilentlyContinue)) {
    Write-Host 'ERROR: java.exe not found on PATH.' -ForegroundColor Red
    exit 1
}
if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
    Write-Host 'ERROR: npm.cmd not found on PATH.' -ForegroundColor Red
    exit 1
}

$localEnv = Load-DotEnvFile $BackendEnvLocal
if ([string]::IsNullOrWhiteSpace($localEnv['LOCAL_DB_PASSWORD']) -or $localEnv['LOCAL_DB_PASSWORD'] -like '<*>') {
    Write-Host 'ERROR: LOCAL_DB_PASSWORD is missing or unset in backend\.env.local. Run .\setup-local.ps1.' -ForegroundColor Red
    exit 1
}
if ([string]::IsNullOrWhiteSpace($localEnv['LOCAL_JWT_SECRET']) -or $localEnv['LOCAL_JWT_SECRET'] -like '<*>') {
    Write-Host 'ERROR: LOCAL_JWT_SECRET is missing or unset in backend\.env.local. Run .\setup-local.ps1.' -ForegroundColor Red
    exit 1
}

$existing = Read-ExistingTracking
$newlyStarted = [System.Collections.Generic.List[hashtable]]::new()

$tracking = [ordered]@{
    projectRoot = $ProjectRoot
    startedAt   = (Get-Date).ToString('o')
    postgres    = @{
        dataDir           = $PgDataDir
        port              = $PgPort
        pid               = $null
        startedByLauncher = $false
    }
    aiService   = @{
        port              = $AiPort
        pid               = $null
        startedByLauncher = $false
    }
    backend     = @{
        port              = $BackendPort
        pid               = $null
        startedByLauncher = $false
    }
    frontend    = @{
        port              = $FrontendPort
        pid               = $null
        listenerPid       = $null
        startedByLauncher = $false
    }
}

try {
    # ------------------------------------------------------------------
    # 1. Dedicated PostgreSQL 18 Instance (127.0.0.1:5434)
    # ------------------------------------------------------------------
    Write-Host '[1/4] Checking PostgreSQL 18 (127.0.0.1:5434)...'
    $pgLog = Join-Path $LogDir 'postgres.log'
    $pgStatusOut = Join-Path $LogDir 'pg_ctl-status.out.log'
    $pgStatusErr = Join-Path $LogDir 'pg_ctl-status.err.log'
    $pgStartOut = Join-Path $LogDir 'pg_ctl-start.out.log'
    $pgStartErr = Join-Path $LogDir 'pg_ctl-start.err.log'

    $pgStatusCode = Invoke-BoundedTool -FilePath $PgCtlExe `
        -ArgumentList @('status', '-D', "`"$PgDataDir`"") `
        -StdOutLog $pgStatusOut `
        -StdErrLog $pgStatusErr `
        -TimeoutSeconds 10
    $pgRunning = ($pgStatusCode -eq 0)

    if ($pgRunning) {
        $postmasterPidFile = Join-Path $PgDataDir 'postmaster.pid'
        $pgPid = $null
        if (Test-Path -LiteralPath $postmasterPidFile) {
            $pgPid = [int]((Get-Content -LiteralPath $postmasterPidFile -TotalCount 1).Trim())
        }

        $pgListeners = Get-ListeningPids $PgPort
        if ($pgListeners.Count -eq 0) {
            throw "PostgreSQL at $PgDataDir is running (PID: $pgPid), but nothing is listening on port $PgPort."
        }
        if ($null -ne $pgPid -and ($pgListeners -notcontains $pgPid)) {
            $conflictInfo = Get-ProcInfo $pgListeners[0]
            throw "Port $PgPort is occupied by PID $($pgListeners[0]) ($($conflictInfo.Name)) instead of $PgDataDir (PID: $pgPid)."
        }

        Write-Host "  Found existing CareerVelocity PostgreSQL instance (PID: $pgPid); verifying readiness..."
        Wait-PostgresReady -Port $PgPort -TimeoutSeconds 15 -LogDir $LogDir | Out-Null

        $tracking.postgres.pid = $pgPid
        if ($null -ne $existing -and $existing.postgres.startedByLauncher -eq $true -and $existing.postgres.pid -eq $pgPid) {
            $tracking.postgres.startedByLauncher = $true
        }
        Write-Host "  PostgreSQL already running and accepting connections (PID: $pgPid) on 127.0.0.1:$PgPort." -ForegroundColor Yellow
    } else {
        $pgListeners = Get-ListeningPids $PgPort
        if ($pgListeners.Count -gt 0) {
            $conflictPid = $pgListeners[0]
            $proc = Get-ProcInfo $conflictPid
            throw "Port $PgPort is already in use by PID $conflictPid ($($proc.Name)). Refusing to terminate unrelated processes."
        }

        Write-Host "  Starting dedicated PostgreSQL instance from $PgDataDir..."
        $pgStartCode = Invoke-BoundedTool -FilePath $PgCtlExe `
            -ArgumentList @('start', '-D', "`"$PgDataDir`"", '-l', "`"$pgLog`"", '-o', "`"-p $PgPort -h 127.0.0.1`"", '-w') `
            -StdOutLog $pgStartOut `
            -StdErrLog $pgStartErr `
            -TimeoutSeconds 30
        if ($pgStartCode -ne 0) {
            if (Test-Path -LiteralPath $pgStartErr) {
                Get-Content -LiteralPath $pgStartErr -Tail 20 | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
            }
            if (Test-Path -LiteralPath $pgLog) {
                Get-Content -LiteralPath $pgLog -Tail 20 | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
            }
            throw "Failed to start PostgreSQL from $PgDataDir (pg_ctl exit code: $pgStartCode). Check $pgLog."
        }

        Write-Host '  pg_ctl returned; verifying readiness via pg_isready...'
        Wait-PostgresReady -Port $PgPort -TimeoutSeconds 20 -LogDir $LogDir | Out-Null

        $postmasterPidFile = Join-Path $PgDataDir 'postmaster.pid'
        $pgPid = if (Test-Path -LiteralPath $postmasterPidFile) {
            [int]((Get-Content -LiteralPath $postmasterPidFile -TotalCount 1).Trim())
        } else { $null }

        $tracking.postgres.pid = $pgPid
        $tracking.postgres.startedByLauncher = $true
        $newlyStarted.Add(@{ type = 'postgres' })
        Write-Host "  PostgreSQL started and accepting connections (PID: $pgPid) on 127.0.0.1:$PgPort." -ForegroundColor Green
    }

    # ------------------------------------------------------------------
    # 2. FastAPI AI Service (127.0.0.1:8000)
    # ------------------------------------------------------------------
    Write-Host '[2/4] Checking FastAPI AI Service (127.0.0.1:8000)...'
    $aiOut = Join-Path $LogDir 'ai-service.out.log'
    $aiErr = Join-Path $LogDir 'ai-service.err.log'
    $aiListeners = Get-ListeningPids $AiPort

    if ($aiListeners.Count -gt 0) {
        $matchedAiPid = $null
        foreach ($lPid in $aiListeners) {
            $info = Get-ProcInfo $lPid
            $cmd = [string]$info.CommandLine
            $exe = [string]$info.ExecutablePath
            if (($cmd -like "*$AiVenvDir*") -or ($exe -like "*$AiVenvDir*") -or ($cmd -like "*$AiDir*") -or ($null -ne $existing -and $existing.aiService.pid -eq $lPid)) {
                $matchedAiPid = $lPid
                break
            }
        }
        if ($null -eq $matchedAiPid) {
            $conflictInfo = Get-ProcInfo $aiListeners[0]
            throw "Port $AiPort is already in use by an unrelated process (PID $($aiListeners[0]): $($conflictInfo.Name))."
        }
        $tracking.aiService.pid = $matchedAiPid
        if ($null -ne $existing -and $existing.aiService.startedByLauncher -eq $true -and $existing.aiService.pid -eq $matchedAiPid) {
            $tracking.aiService.startedByLauncher = $true
        }
        Wait-HttpHealth -Name 'FastAPI AI Service' -Url 'http://127.0.0.1:8000/health' -TimeoutSeconds 10 `
            -Process $null -StdErrLog $aiErr -StdOutLog $aiOut -ValidateBody {
                param($body) ($body | ConvertFrom-Json).status -eq 'ok'
            } | Out-Null
        Write-Host "  FastAPI AI Service already running and healthy (PID: $matchedAiPid)." -ForegroundColor Yellow
    } else {
        $aiEnv = @{
            ALLOWED_ORIGIN = 'http://127.0.0.1:8080'
        }
        $aiProc = Start-ProcessWithScopedEnv -FilePath $AiPython `
            -ArgumentList @('-m', 'uvicorn', 'app.main:app', '--host', '127.0.0.1', '--port', "$AiPort") `
            -WorkingDirectory $AiDir `
            -EnvVars $aiEnv `
            -StdOutLog $aiOut `
            -StdErrLog $aiErr

        $tracking.aiService.pid = $aiProc.Id
        $tracking.aiService.startedByLauncher = $true
        $newlyStarted.Add(@{ type = 'process'; pid = $aiProc.Id })

        Wait-HttpHealth -Name 'FastAPI AI Service' -Url 'http://127.0.0.1:8000/health' -TimeoutSeconds 45 `
            -Process $aiProc -StdErrLog $aiErr -StdOutLog $aiOut -ValidateBody {
                param($body) ($body | ConvertFrom-Json).status -eq 'ok'
            } | Out-Null
        Write-Host "  FastAPI AI Service healthy (PID: $($aiProc.Id)) at http://127.0.0.1:$AiPort." -ForegroundColor Green
    }

    # ------------------------------------------------------------------
    # 3. Spring Boot Backend (127.0.0.1:8080)
    # ------------------------------------------------------------------
    Write-Host '[3/4] Checking Spring Boot Backend (127.0.0.1:8080)...'
    $beOut = Join-Path $LogDir 'backend.out.log'
    $beErr = Join-Path $LogDir 'backend.err.log'
    $beListeners = Get-ListeningPids $BackendPort

    if ($beListeners.Count -gt 0) {
        $matchedBePid = $null
        foreach ($lPid in $beListeners) {
            $info = Get-ProcInfo $lPid
            $cmd = [string]$info.CommandLine
            if (($cmd -like '*career-ready-backend*') -or ($null -ne $existing -and $existing.backend.pid -eq $lPid)) {
                $matchedBePid = $lPid
                break
            }
        }
        if ($null -eq $matchedBePid) {
            $conflictInfo = Get-ProcInfo $beListeners[0]
            throw "Port $BackendPort is already in use by an unrelated process (PID $($beListeners[0]): $($conflictInfo.Name))."
        }
        $tracking.backend.pid = $matchedBePid
        if ($null -ne $existing -and $existing.backend.startedByLauncher -eq $true -and $existing.backend.pid -eq $matchedBePid) {
            $tracking.backend.startedByLauncher = $true
        }
        Wait-HttpHealth -Name 'Spring Boot Backend' -Url 'http://127.0.0.1:8080/api/health' -TimeoutSeconds 15 `
            -Process $null -StdErrLog $beErr -StdOutLog $beOut -ValidateBody {
                param($body) ($body | ConvertFrom-Json).status -eq 'UP'
            } | Out-Null
        Write-Host "  Spring Boot Backend already running and healthy (PID: $matchedBePid)." -ForegroundColor Yellow
    } else {
        $beEnv = @{}
        foreach ($k in $localEnv.Keys) { $beEnv[$k] = $localEnv[$k] }
        $beEnv['SPRING_PROFILES_ACTIVE'] = 'local'
        $beEnv['DOTENV_FILENAME'] = '.env.local'

        $beProc = Start-ProcessWithScopedEnv -FilePath 'java.exe' `
            -ArgumentList @('-jar', "`"$BackendJar`"", '--spring.profiles.active=local') `
            -WorkingDirectory $BackendDir `
            -EnvVars $beEnv `
            -StdOutLog $beOut `
            -StdErrLog $beErr

        $tracking.backend.pid = $beProc.Id
        $tracking.backend.startedByLauncher = $true
        $newlyStarted.Add(@{ type = 'process'; pid = $beProc.Id })

        Wait-HttpHealth -Name 'Spring Boot Backend' -Url 'http://127.0.0.1:8080/api/health' -TimeoutSeconds 90 `
            -Process $beProc -StdErrLog $beErr -StdOutLog $beOut -ValidateBody {
                param($body) ($body | ConvertFrom-Json).status -eq 'UP'
            } | Out-Null
        Write-Host "  Spring Boot Backend healthy (PID: $($beProc.Id)) at http://127.0.0.1:$BackendPort." -ForegroundColor Green
    }

    # ------------------------------------------------------------------
    # 4. React Vite Frontend (localhost:5173)
    # ------------------------------------------------------------------
    Write-Host '[4/4] Checking React Frontend (localhost:5173)...'
    $feOut = Join-Path $LogDir 'frontend.out.log'
    $feErr = Join-Path $LogDir 'frontend.err.log'
    $feListeners = Get-ListeningPids $FrontendPort

    if ($feListeners.Count -gt 0) {
        $matchedFePid = $null
        foreach ($lPid in $feListeners) {
            $info = Get-ProcInfo $lPid
            $cmd = [string]$info.CommandLine
            if (($cmd -like "*$FrontendDir*") -or ($null -ne $existing -and $existing.frontend.listenerPid -eq $lPid)) {
                $matchedFePid = $lPid
                break
            }
        }
        if ($null -eq $matchedFePid) {
            $conflictInfo = Get-ProcInfo $feListeners[0]
            throw "Port $FrontendPort is already in use by an unrelated process (PID $($feListeners[0]): $($conflictInfo.Name))."
        }
        $tracking.frontend.listenerPid = $matchedFePid
        if ($null -ne $existing -and $existing.frontend.startedByLauncher -eq $true) {
            $tracking.frontend.pid = $existing.frontend.pid
            $tracking.frontend.startedByLauncher = $true
        }
        Wait-HttpHealth -Name 'React Frontend' -Url 'http://localhost:5173' -TimeoutSeconds 10 `
            -Process $null -StdErrLog $feErr -StdOutLog $feOut -ValidateBody $null | Out-Null
        Write-Host "  React Frontend already running (PID: $matchedFePid)." -ForegroundColor Yellow
    } else {
        $feEnv = @{
            VITE_API_BASE_URL = 'http://127.0.0.1:8080'
        }
        $feProc = Start-ProcessWithScopedEnv -FilePath 'cmd.exe' `
            -ArgumentList @('/c', 'npm.cmd run dev') `
            -WorkingDirectory $FrontendDir `
            -EnvVars $feEnv `
            -StdOutLog $feOut `
            -StdErrLog $feErr

        $tracking.frontend.pid = $feProc.Id
        $tracking.frontend.startedByLauncher = $true
        $newlyStarted.Add(@{ type = 'processTree'; pid = $feProc.Id })

        Wait-HttpHealth -Name 'React Frontend' -Url 'http://localhost:5173' -TimeoutSeconds 45 `
            -Process $feProc -StdErrLog $feErr -StdOutLog $feOut -ValidateBody $null | Out-Null

        $feListenersAfter = Get-ListeningPids $FrontendPort
        if ($feListenersAfter.Count -eq 0) {
            throw "React Frontend did not bind to port $FrontendPort."
        }
        $tracking.frontend.listenerPid = $feListenersAfter[0]
        Write-Host "  React Frontend ready at http://localhost:$FrontendPort (Launcher PID: $($feProc.Id))." -ForegroundColor Green
    }

    Save-Tracking $tracking

    Write-Host ''
    Write-Host '=== CareerVelocity is READY ===' -ForegroundColor Green
    Write-Host "  Frontend : http://localhost:$FrontendPort"
    Write-Host "  Backend  : http://127.0.0.1:$BackendPort/api/health"
    Write-Host "  AI       : http://127.0.0.1:$AiPort/health"
    Write-Host "  Postgres : 127.0.0.1:$PgPort ($PgDataDir)"
    Write-Host "  Logs     : $LogDir"

    if (-not $NoBrowser) {
        Start-Process "http://localhost:$FrontendPort"
    }
    exit 0

} catch {
    Write-Host ''
    Write-Host "STARTUP FAILED: $($_.Exception.Message)" -ForegroundColor Red

    if ($newlyStarted.Count -gt 0) {
        Write-Host 'Rolling back processes started during this failed run...' -ForegroundColor Yellow
        for ($i = $newlyStarted.Count - 1; $i -ge 0; $i--) {
            $entry = $newlyStarted[$i]
            try {
                if ($entry.type -eq 'postgres') {
                    Invoke-BoundedTool -FilePath $PgCtlExe `
                        -ArgumentList @('stop', '-D', "`"$PgDataDir`"", '-m', 'fast', '-w') `
                        -StdOutLog (Join-Path $LogDir 'pg_ctl-stop.out.log') `
                        -StdErrLog (Join-Path $LogDir 'pg_ctl-stop.err.log') `
                        -TimeoutSeconds 20 | Out-Null
                } elseif ($entry.type -eq 'processTree') {
                    $children = Get-CimInstance Win32_Process -Filter "ParentProcessId = $($entry.pid)" -ErrorAction SilentlyContinue
                    foreach ($c in $children) {
                        Stop-Process -Id $c.ProcessId -Force -ErrorAction SilentlyContinue
                    }
                    Stop-Process -Id $entry.pid -Force -ErrorAction SilentlyContinue
                } elseif ($entry.type -eq 'process') {
                    Stop-Process -Id $entry.pid -Force -ErrorAction SilentlyContinue
                }
            } catch { }
        }
    }
    exit 1
} finally {
    $localEnv = $null
}
