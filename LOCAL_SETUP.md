# CareerVelocity — Local & Offline Setup Guide (Windows)

This project supports an isolated local execution mode that runs completely on loopback (`127.0.0.1` / `localhost`) with zero dependency on Vercel, Render, or Supabase cloud services.

## Local Architecture

| Component | Address / Location | Notes |
|---|---|---|
| React Frontend (Vite) | `http://localhost:5173` | `VITE_API_BASE_URL=http://127.0.0.1:8080` |
| Spring Boot Backend | `http://127.0.0.1:8080` | Profile `local`, compiled JAR, `backend\.env.local` |
| FastAPI AI Service | `http://127.0.0.1:8000` | `ai-service\.venv\Scripts\python.exe` |
| PostgreSQL 18.6 | `127.0.0.1:5434` | Dedicated data dir `D:\CareerVelocity_DB`, DB `career_ready`, user `career_user` |
| Local Resume Storage | `backend\local-storage\resumes\` | Gitignored; short-lived HMAC-signed HTTP download URLs |

> **Isolation Guarantees:**
> - Production files (`backend\.env`, `application.yml`, `db/migration/V1..V8`) remain untouched.
> - PostgreSQL instances on ports `5432` and `5433` are never accessed or stopped.
> - Unrelated services (such as AriQode or ParkShare) are never modified or terminated.

---

## 1. One-Time Local Environment Setup

Run `setup-local.ps1` from PowerShell inside `D:\Sajju clg files\Projects\Final year project`:

```powershell
.\setup-local.ps1
```

What it does:
1. Prompts securely (`Read-Host -AsSecureString`, never echoed or logged) for the `career_user` PostgreSQL password.
2. Generates persistent cryptographically secure 256-bit Base64 values for `LOCAL_JWT_SECRET` and `LOCAL_STORAGE_SIGNING_SECRET`.
3. Writes ignored files `backend\.env.local` and `frontend\.env.local` without modifying any production `.env`.
4. Verifies via `git check-ignore` that both `.env.local` files are excluded from Git.
5. Creates `backend\local-storage\resumes` if missing.

---

## 2. Bundled Offline Fonts & Icons

`frontend\index.html` and `frontend\src\index.css` use locally installed npm font packages instead of `fonts.googleapis.com`:
* `@fontsource/montserrat` (SIL OFL-1.1 license in `frontend\node_modules\@fontsource\montserrat\LICENSE`) — weights `100`–`900` and italic weights `100, 200, 300, 400, 600, 700`
* `material-symbols` (`material-symbols/outlined.css`, Apache-2.0 license in `frontend\node_modules\material-symbols\LICENSE`)

To verify the production frontend bundle compiles cleanly offline:
```powershell
cd "D:\Sajju clg files\Projects\Final year project\frontend"
npm run build
```

---

## 3. Single-Click Startup & Shutdown

### Start All Services
Double-click **`start-project.bat`** (or run `.\start-project.ps1` in PowerShell).

Startup order & health checks:
1. Checks `pg_ctl.exe status -D D:\CareerVelocity_DB`. If stopped, starts PostgreSQL on `127.0.0.1:5434`.
2. Starts FastAPI on `127.0.0.1:8000` and waits for `GET http://127.0.0.1:8000/health` (`{"status":"ok"}`).
3. Starts the compiled Spring Boot JAR (`--spring.profiles.active=local`, loading `backend\.env.local`) on `127.0.0.1:8080` and waits for `GET http://127.0.0.1:8080/api/health` (`{"status":"UP"}`).
4. Starts React (`npm run dev` on `localhost:5173`) and waits for HTTP `200`.
5. Records launcher-owned PIDs in `.local-runtime\pids.json` and opens `http://localhost:5173`.

Logs are saved under `.local-runtime\logs\`.

### Stop Services
Double-click **`stop-project.bat`** (or run `.\stop-project.ps1` in PowerShell).

- Stops **only** the processes tracked in `.local-runtime\pids.json` after verifying process command lines/paths belong to CareerVelocity.
- Gracefully stops `D:\CareerVelocity_DB` via `pg_ctl.exe stop -D D:\CareerVelocity_DB -m fast` if started by the launcher (pass `.\stop-project.ps1 -ForcePostgres` to also stop `D:\CareerVelocity_DB` if it was started manually beforehand).

---

## 4. Offline Verification Checklist (Wi-Fi Disconnected)

1. Run `.\stop-project.ps1 -ForcePostgres` so all services start cleanly via the launcher.
2. Disconnect Wi-Fi / turn on Airplane Mode on Windows.
3. Run `start-project.bat` and verify `http://localhost:5173` opens automatically.
4. Confirm UI renders Montserrat typography and Material Symbols icons cleanly (check DevTools → Network for zero failed external font requests).
5. Register or sign in, save a Career Goal, upload a PDF resume, download it from the Profile page, run Resume Analysis, and generate a Learning Roadmap.
6. Run `stop-project.bat`, then run `start-project.bat` again, log back in, and verify your user account, career goal, resume download, analysis report, and roadmap persist across restarts.
