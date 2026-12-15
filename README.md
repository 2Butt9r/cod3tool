# Cod3Tool

## Project layout (reorganized 2026-12-15)

- Cod3Tool/ iPhone app (SwiftUI), Cod3ToolAgent/ Windows agent (C#/.NET), Cod3ToolSignaling/ signaling+relay server (Go)
- docs/ specs and progress: rules.md, todo.md, DECISIONS.md, BLOCKED.md, MUSE-NOTES.md
- scripts/loop.ps1 local agent loop, start with: .\scripts\loop.ps1
- logs/loop.log loop output
- Tests/ iOS app tests (project.yml references ../Tests, do not move), spike-sandbox/ spike test root (path hardcoded in Spike code, do not move)
- _archive/ old reference clones and backups; agent must ignore it

---

# 卡住的那一步 + loop 優化

## 卡住的是哪一步

`todo.md` 第一個未勾項目：「電腦端服務：本機檔案服務、Terminal / PTY 服務、Git 服務」。

它卡住不是模型笨，是這一項本身有問題：檔案和 Terminal 在 Spike 5 就做完了
（SFTP root jail + shell/exec），只剩「Git 服務」範圍沒定。模型每輪都重新想
「要不要另做一套服務」，想不出結論就一直思考。

## 我幫你完成的方式

定案寫進 `DECISIONS.md` §16，`todo.md` 該項已勾掉：

- 不另做 RPC、不開新 port、不用 Windows OpenSSH。
- 檔案 = SFTP subsystem，Terminal = shell/PTY channel，
  Git = SSH exec channel 跑電腦上的 `git` CLI。
- Phase 1 只驗證 exec 能跑 `git --version`（併入 Phase 1 驗收項），
  Git UI 全部留 Phase 7。

把這包裡的 `todo.md`、`DECISIONS.md` 蓋回專案根目錄，loop 下一輪就會直接做
「iPhone 配對流程」，不會再卡這一項。

## loop.ps1 v2 改了什麼

1. **不再把整份 rules.md 複製成 .clinerules**。v1 每輪先塞 370 行 rules +
   DECISIONS + todo 給 27B 本地模型，context 光前言就吃掉一大半，剩下思考空間
   不夠就空轉。改用這包附的精簡版 `.clinerules`（約 1.7 KB），細節要查再 grep。
2. **直接把該做的那一項貼給模型**，不用它自己找第一個未勾項目。
3. **每輪 20 分鐘硬逾時**，只思考不動手的 session 直接砍掉。
4. **同一項失敗 2 輪就停**並寫 `BLOCKED.md`，不再無限重試同一項。
5. 每輪輸出存 `logs\round-N.log`，並印 `git diff --stat`，看得出有沒有真的改東西。

## Cline / Ollama 設定建議

- Context Window 設 **32768** 就好（VRAM 夠、且 `ollama ps` 顯示 100% GPU 才考慮 65536；
  太大會 offload 到 CPU，思考變超慢）。
- 開 **Use Compact Prompt**（Cline 設定 → Features），本地模型專用精簡 system prompt。
- Request Timeout 拉到 300000 ms 以上，避免長 prefill 被切斷。
- 模型保持載入：不要讓 Ollama 每輪冷啟動載入 27B。

## 使用方式

把 `loop.ps1`、`.clinerules`、`todo.md`、`DECISIONS.md` 放進專案根目錄
（`C:\Users\User\Desktop\cod3tool`），在該資料夾開 PowerShell：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\loop.ps1
```

可選參數：`-TimeoutMinutes 15`、`-MaxRounds 20`。

## 順便一起做的（2026-12-14 第二批）

- `rules.md` 裡過時的 Citadel 說法改成已定案的 swift-nio-ssh，模型不會再去試 Citadel。
- Phase 1 後面幾個大項目拆成一輪做得完的小項：配對流程 1/3–3/3、主畫面 1/2–2/2、
  PairingService 1/2–2/2，每項寫明檔案與驗證方式。
- `DECISIONS.md` §17 補信令協定契約表，手機端照表實作、不用自己發明訊息格式。
- §18 SmartScreen 安裝步驟 + 版本檢查預設，todo 已加對應項目。
- §19 TLS 名稱規格先備好（DuckDNS/自有網域 + DNS-01），等你提供名稱 Agent 再實作；
  這項沒放進 todo 勾選清單，不會卡 loop。
