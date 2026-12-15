$ErrorActionPreference = "Continue"
$ProjectDir = "C:\Users\User\Desktop\cod3tool"
Set-Location $ProjectDir

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$Prompt = @"
Read .clinerules. Do ONLY the exact todo item given at the end of this prompt.
Do not read all of docs/todo.md, docs/DECISIONS.md, or docs/rules.md; grep only the section the item references.
先用工具查現有程式碼/套件，不要空想超過 3 句

Rules:
1. Keep thinking minimal and direct. Your first file edit must happen within your first 5 tool calls; a round with zero edits is a failed round. Do not overthink or second-guess; edit/create files and run checks immediately after reading required specs.
2. Work on ONLY ONE todo item in this session, including build/syntax/test checks and fixes.
3. Once verified, mark that item as - [x] in docs/todo.md, output DONE, and stop immediately without starting the next item or asking for confirmation.
"@


# Install slim .clinerules once (full docs/rules.md swamps a local model).
$SlimRules = @"
# Cod3Tool — slim rules for local model (full spec: docs/rules.md, read only the section you need)

- One todo item per session. The prompt gives you the exact item; do not pick another.
- Before starting, if docs/MUSE-NOTES.md exists, read its latest note for your exact todo item and follow it; ignore notes for other items or marked applied.
- Ignore _archive/ entirely; it holds old reference copies and backups, not current code.
- Anti-overthinking (hard rules): your FIRST file edit must happen within your first 5 tool calls. Read at most 3 files before it; if you still feel unsure, write the smallest useful file anyway and fix it after. Never re-read a file you already read this round, and never re-verify a fact already verified in docs/DECISIONS.md or docs/MUSE-NOTES.md. One design decision, then code: if two approaches both fit the spec, pick the simpler one, note it in docs/DECISIONS.md, and move on. Planning longer than 5 lines is forbidden; thinking about what a file probably contains instead of opening it is forbidden. A round with zero edits is a failed round.
- Before editing: search existing code for the feature (grep / list files). If it already
  exists, verify it (build/test), check the todo item, and stop. Do not redesign.
- Read at most 3 files before your first edit or command. Never read all of docs/rules.md,
  docs/todo.md, or docs/DECISIONS.md; grep for the relevant heading/keyword instead.
- Keep thinking short. No plans longer than 5 lines. Act, then verify.
- Small unspecified details: decide yourself, append one line to docs/DECISIONS.md.
  Big matters (product direction, money, registering a service, deleting a feature,
  security rules): stop and write the question into docs/BLOCKED.md.
- Stack: iOS pure SwiftUI (Cod3Tool/), Windows 電腦端 C#/.NET (Cod3ToolAgent/),
  signaling Go (Cod3ToolSignaling/). Bundle ID com.butt9r.cod3tool. iPhone only.
- Connection: all traffic via Taiwan FRP relay chung-cht1.taiwanfrp.me:18443, WSS only,
  no plaintext, no ATS exceptions. 電腦端 SSH server binds 127.0.0.1 only.
- GitHub: repo Cod3Tool (public) via gh only. At least 1 hour between commits/pushes/
  Actions runs. Batch a milestone into one commit. Never commit secrets.
  Do not create OAuth Apps or invent Client ID/callback (App GitHub login: before Phase 7).
- Verify with the smallest relevant check: dotnet build (agent), go build/vet/test
  (signaling), swift build/test or CI note (iOS, no local Swift toolchain on Windows).
- When the item is verified: mark it - [x] in docs/todo.md with a short dated note, output
  DONE, stop. Do not start the next item.
"@
if (-not (Test-Path ".clinerules") -or (Get-Item ".clinerules").Length -gt 15000) {
    if (Test-Path ".clinerules") { Copy-Item ".clinerules" ".clinerules.full.bak" -Force }
    Set-Content ".clinerules" $SlimRules -Encoding UTF8
    Write-Host "[OK] Installed slim .clinerules" -ForegroundColor Green
}

$Round = 1
$LogFile = "logs\loop.log"

while ($true) {
    if (-not (Test-Path "docs\todo.md")) {
        Write-Host "[ERROR] docs\todo.md not found." -ForegroundColor Red
        break
    }

    # NOTE: do not copy docs/rules.md into .clinerules; slim .clinerules is installed below.

    $TodoContent = Get-Content "docs\todo.md" -Raw -Encoding UTF8
    if ($TodoContent -notmatch "- \[ \]") {
        Write-Host "[DONE] All docs/todo.md items completed." -ForegroundColor Green
        break
    }

    $NextTask = ($TodoContent -split "`r?`n" | Where-Object { $_ -match "^\s*- \[ \]" } | Select-Object -First 1).Trim()
    Write-Host "==========================================" -ForegroundColor DarkGray
    Write-Host "[Round $Round] Starting fresh Cline session" -ForegroundColor Cyan
    Write-Host "Target: $NextTask" -ForegroundColor White
    Write-Host "==========================================" -ForegroundColor DarkGray

    "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] Round $Round : $NextTask" | Add-Content $LogFile -Encoding Unicode
    cline -y ($Prompt + "`n`nExact todo item:`n" + $NextTask) 2>&1 | Tee-Object -FilePath $LogFile -Append

    Write-Host "[Round $Round] Finished (ExitCode: $LASTEXITCODE). Sleeping 3s..." -ForegroundColor Yellow
    Start-Sleep -Seconds 3
    $Round++
}