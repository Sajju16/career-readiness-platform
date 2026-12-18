<#
.SYNOPSIS
    Stops only CareerVelocity services started by start-project.ps1.
.DESCRIPTION
    - Verifies process identity before stopping any process.
    - Stops React frontend, Spring Boot backend, and FastAPI AI service tracked in .local-runtime\pids.json.
    - Gracefully stops CareerVelocity's dedicated PostgreSQL 18 instance (D:\CareerVelocity_DB)
      only if started by the launcher (or when -ForcePostgres is explicitly passed).
    - Never terminates PostgreSQL on ports 5432 or 5433, and never touches AriQode or ParkShare.
#>

[CmdletBinding()]
param(
    [switch]$ForcePostgres
)

$ErrorActionPreference = 'Stop'

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RuntimeDir = Join-Path $ProjectRoot '.local-runtime'
$LogDir = Join-Path $RuntimeDir 'logs'
$PidFile = Join-Path $RuntimeDir 'pids.json'

$PgCtlExe = 'C:\Program Files\PostgreSQL\18\bin\pg_ctl.exe'
$PgDataDir = 'D:\CareerVelocity_DB'
$FrontendDir = Join-Path $ProjectRoot 'frontend'
$AiDir = Join-Path $ProjectRoot 'ai-service'
$AiVenvDir = Join-Path $AiDir '.venv'

function Invoke-BoundedTool {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList,
        [string]$StdOutLog,
        [string]$StdErrLog,
        [int]$TimeoutSeconds = 20
    )

    New-Item -ItemType Directory -Path (Split-Path -Parent $StdOutLog) -Force | Out-Null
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

function Get-ProcInfo([int]$ProcessId) {
    return Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
}

function Get-DescendantPids([int]$ParentPid) {
    $result = [System.Collections.Generic.List[int]]::new()
    $queue = [System.Collections.Generic.Queue[int]]::new()
    $queue.Enqueue($ParentPid)

    $allProcs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue
    while ($queue.Count -gt 0) {
        $current = $queue.Dequeue()
        foreach ($p in $allProcs) {
            if ($p.ParentProcessId -eq $current) {
                $childId = [int]$p.ProcessId
                if (-not $result.Contains($childId)) {
                    $result.Add($childId)
                    $queue.Enqueue($childId)
                }
            }
        }
    }
    return $result
}

function Stop-VerifiedProcess([int]$TargetPid, [string]$Label, [scriptblock]$IdentityCheck) {
    if ($TargetPid -le 0) { return }
    $info = Get-ProcInfo $TargetPid
    if ($null -eq $info) {
        Write-Host "  $Label (PID: $TargetPid) is already stopped."
        return
    }
    $cmd = [string]$info.CommandLine
    $exe = [string]$info.ExecutablePath
    if (-not (& $IdentityCheck $info $cmd $exe)) {
        Write-Host "  SKIPPED $Label (PID: $TargetPid): process identity mismatch ($($info.Name))." -ForegroundColor Yellow
        return
    }
    Stop-Process -Id $TargetPid -Force -ErrorAction SilentlyContinue
    Write-Host "  Stopped $Label (PID: $TargetPid)." -ForegroundColor Green
}

Write-Host '=== Stopping CareerVelocity Local Services ===' -ForegroundColor Cyan

$tracking = $null
if (Test-Path -LiteralPath $PidFile) {
    try {
        $tracking = Get-Content -LiteralPath $PidFile -Raw | ConvertFrom-Json
    } catch {
        Write-Host "WARNING: Could not parse $PidFile." -ForegroundColor Yellow
    }
}

if ($null -eq $tracking) {
    Write-Host 'No launcher tracking file (.local-runtime\pids.json) found.' -ForegroundColor Yellow
    Write-Host 'No application processes were terminated (to protect unrelated running services).' -ForegroundColor Yellow
} else {
    # 1. Stop React Frontend (only if started by launcher)
    if ($tracking.frontend.startedByLauncher -eq $true) {
        $feRootPid = if ($tracking.frontend.pid) { [int]$tracking.frontend.pid } else { 0 }
        $feListenerPid = if ($tracking.frontend.listenerPid) { [int]$tracking.frontend.listenerPid } else { 0 }

        if ($feRootPid -gt 0 -and (Get-ProcInfo $feRootPid)) {
            $descendants = Get-DescendantPids $feRootPid
            for ($i = $descendants.Count - 1; $i -ge 0; $i--) {
                $dPid = $descendants[$i]
                Stop-VerifiedProcess -TargetPid $dPid -Label 'React Frontend child' -IdentityCheck {
                    param($info, $cmd, $exe)
                    ($cmd -like "*$FrontendDir*") -or ($cmd -like '*vite*') -or ($cmd -like '*npm*')
                }
            }
            Stop-VerifiedProcess -TargetPid $feRootPid -Label 'React Frontend launcher' -IdentityCheck {
                param($info, $cmd, $exe)
                ($cmd -like '*npm*run*dev*') -or ($cmd -like "*$FrontendDir*")
            }
        }

        if ($feListenerPid -gt 0 -and (Get-ProcInfo $feListenerPid)) {
            Stop-VerifiedProcess -TargetPid $feListenerPid -Label 'React Frontend listener' -IdentityCheck {
                param($info, $cmd, $exe)
                ($cmd -like "*$FrontendDir*")
            }
        }
    } else {
        Write-Host '  React Frontend was not started by the launcher; skipping.'
    }

    # 2. Stop Spring Boot Backend (only if started by launcher)
    if ($tracking.backend.startedByLauncher -eq $true -and $tracking.backend.pid) {
        Stop-VerifiedProcess -TargetPid ([int]$tracking.backend.pid) -Label 'Spring Boot Backend' -IdentityCheck {
            param($info, $cmd, $exe)
            ($cmd -like '*career-ready-backend*') -and ($info.Name -like 'java*')
        }
    } else {
        Write-Host '  Spring Boot Backend was not started by the launcher; skipping.'
    }

    # 3. Stop FastAPI AI Service (only if started by launcher)
    if ($tracking.aiService.startedByLauncher -eq $true -and $tracking.aiService.pid) {
        Stop-VerifiedProcess -TargetPid ([int]$tracking.aiService.pid) -Label 'FastAPI AI Service' -IdentityCheck {
            param($info, $cmd, $exe)
            ($cmd -like "*$AiVenvDir*") -or ($exe -like "*$AiVenvDir*") -or ($cmd -like "*$AiDir*")
        }
    } else {
        Write-Host '  FastAPI AI Service was not started by the launcher; skipping.'
    }
}

# 4. Dedicated PostgreSQL 18 Instance (D:\CareerVelocity_DB only — never ports 5432/5433)
$shouldStopPg = $ForcePostgres -or ($null -ne $tracking -and $tracking.postgres.startedByLauncher -eq $true)
if ($shouldStopPg) {
    if (Test-Path -LiteralPath $PgCtlExe) {
        $pgStatus = Invoke-BoundedTool -FilePath $PgCtlExe `
            -ArgumentList @('status', '-D', "`"$PgDataDir`"") `
            -StdOutLog (Join-Path $LogDir 'pg_ctl-stop-status.out.log') `
            -StdErrLog (Join-Path $LogDir 'pg_ctl-stop-status.err.log') `
            -TimeoutSeconds 10
        if ($pgStatus -eq 0) {
            $pgStopCode = Invoke-BoundedTool -FilePath $PgCtlExe `
                -ArgumentList @('stop', '-D', "`"$PgDataDir`"", '-m', 'fast', '-w') `
                -StdOutLog (Join-Path $LogDir 'pg_ctl-stop.out.log') `
                -StdErrLog (Join-Path $LogDir 'pg_ctl-stop.err.log') `
                -TimeoutSeconds 30
            if ($pgStopCode -eq 0) {
                Write-Host "  Gracefully stopped CareerVelocity PostgreSQL ($PgDataDir)." -ForegroundColor Green
            } else {
                Write-Host "  WARNING: pg_ctl stop returned exit code $pgStopCode for $PgDataDir." -ForegroundColor Yellow
            }
        } else {
            Write-Host "  CareerVelocity PostgreSQL ($PgDataDir) is already stopped."
        }
    }
} else {
    Write-Host "  PostgreSQL ($PgDataDir) was not started by the launcher; leaving it running (use -ForcePostgres to stop)."
}

if (Test-Path -LiteralPath $PidFile) {
    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
}

Write-Host '=== Shutdown complete ===' -ForegroundColor Cyan
