# Cod3Tool 信令 + 中繼伺服器 — 部署指南（家裡電腦 + Taiwan FRP）

本指南說明如何在家裡電腦部署 Cod3Tool 的信令 + 中繼伺服器，並透過 Taiwan FRP
讓外網（手機 / 其他使用者的電腦端）連進來。

## 1. 架構

```
手機端 / 其他使用者的電腦端
        │  WSS / HTTPS
        ▼
Taiwan FRP：chung-cht1.taiwanfrp.me:18443
（節點：台中中華電信，TCP，KCP 低延遲開啟，
  顯示真實 IP 開啟：proxy_protocol_version = v2）
        │
        ▼
家裡電腦 frpc（主動連出，不用開 port、不用 DDNS）
        │  127.0.0.1:18443
        ▼
信令 + 中繼伺服器（Go，本機 127.0.0.1:18443）
```

- 單一端口 18443 同時承載 `/ws`（信令 JSON）與 `/relay`（中繼二進位）兩個 WebSocket 端點。
- 所有裝置（手機、電腦端）都連同一個端口，靠裝置 ID 分辨，不為每個使用者開端口。
- 伺服器支援 Proxy Protocol v2：能透明地同時接受明文連線（本機 / frpc）與 PPv2 連線
  （FRP 節點轉入），從 PPv2 標頭解析真實 client IP 做限流；解析不到時退回全域限流。
- 中繼只轉發加密後的 SSH 資料，伺服器看不到檔案內容、密碼、私鑰、GitHub token。

## 2. 家裡電腦部署步驟

### 2.1 安裝 Go

- 到 https://go.dev/dl/ 下載 Windows 版安裝（建議 Go 1.22+）。
- 或者直接用 CI 產出的二進位檔，跳過建置。

### 2.2 建置

```bat
cd Cod3ToolSignaling
go build -o cod3tool-server ./cmd/server
```

### 2.3 資料目錄

- 執行時會自動建立 `data/` 目錄並產生 `data/devices.json`（裝置註冊表）。
- 建議把整個 `Cod3ToolSignaling` 資料夾放在固定位置（例如 `C:\Cod3Tool\server\`），
  不要放臨時目錄。

### 2.4 本機測試（無 TLS，僅本機）

```bat
.\cod3tool-server.exe -port 18443
```

看到 `listening on :18443 (no TLS)` 即成功。

### 2.5 本機驗證：兩個 WebSocket 客戶端跑配對流程

用兩個終端窗口各開一個 WS 客戶端（可用 `wscat`：`npm i -g wscat`）：

```bat
:: 窗口 1：模擬電腦端（agent），先註冊
wscat -c ws://127.0.0.1:18443/ws
> {"type":"register","deviceID":"agent-1","payload":{"register":{"name":"MyPC","os":"windows","version":"0.1.0","hostKey":"<base64>"}}}
> {"type":"pairingCode","deviceID":"agent-1","payload":{"pairingCode":{"code":"123456","ttlSeconds":300}}}

:: 窗口 2：模擬手機（phone），用配對碼請求
wscat -c ws://127.0.0.1:18443/ws
> {"type":"pairingRequest","deviceID":"phone-1","payload":{"pairingRequest":{"code":"123456","phoneID":"phone-1"}}}
```

- 窗口 1 應收到 `pairingStatus`（action=requested），回傳
  `{"type":"pairingDecision","deviceID":"agent-1","payload":{"pairingDecision":{"code":"123456","action":"approved"}}}`。
- 窗口 2 應收到 `pairingResponse`（ok=true，附 pairingToken）。
- 兩邊都收到 token 即代表信令流程正常。

## 3. FRP 設定（frpc）

在 Taiwan FRP 控制台新增一條 TCP 隧道（已註冊：`chung-cht1.taiwanfrp.me:18443`）：

| 項目 | 值 |
|---|---|
| 代理名稱 | `cod3tool` |
| 代理類型 | TCP |
| 遠端位址 | `chung-cht1.taiwanfrp.me:18443` |
| 本地 IP | `127.0.0.1` |
| 本地端口 | `18443` |
| KCP 低延遲 | 開啟 |
| 顯示真實 IP | 開啟（`proxy_protocol_version = v2`） |

frpc 端 `frpc.toml` 範例（依控制台實際產出的 token / 欄位為準）：

```toml
serverAddr = "<frp 伺服器位址>"
serverPort = 7000
auth.token = "<token>"

[[proxies]]
name = "cod3tool"
type = "tcp"
localIP = "127.0.0.1"
localPort = 18443
remotePort = 18443
useKCP = true
proxyProtocolVersion = "v2"
```

- 手機端與電腦端一律連 `wss://chung-cht1.taiwanfrp.me:18443/...`，不連家裡 IP。
- 限流依賴真實 client IP：PPv2 解析成功時按 IP 限流（配對碼猜錯 5 次作廢）；
  解析不到時退回全域限流，不會拿 frpc 的 IP 當限流依據。

## 4. TLS 憑證

兩種模式，部署時依 FRP 控制台實際選項定案後，把最終決定寫回 `DECISIONS.md` §3：

### 模式 (a)：frpc 端 https2http（FRP 節點做 TLS 終結）

- 信令端跑明文：`.\cod3tool-server.exe -port 18443`（不帶 cert / key）。
- FRP 節點終結 TLS 後以明文轉給 frpc，frpc 再轉到本地 18443。
- 憑證由 FRP 節點管理，家裡不用管憑證。

### 模式 (b)：信令端自簽 / 自家憑證（FRP 只做 TCP 透傳）

```bat
.\cod3tool-server.exe -port 18443 --cert server.crt --key server.key
```

- FRP 隧道為純 TCP 透傳，TLS 在家裡信令端終結。
- 注意：憑證的 CN / SAN 必須是 `chung-cht1.taiwanfrp.me`，iPhone 才認得；
  自簽憑證 iPhone 預設不信任，需要另行安裝信任，實務上較難，慎用。
- 若該網域無法申請到受信任憑證，應改用模式 (a) 或加反向代理，
  **不要為了省事改明文 WS**。

**鐵律：手機端一律 WSS，禁止明文 WS，禁止加 ATS 例外。**

## 5. 常駐與重啟恢復

### 5.1 Windows 常駐（擇一）

**nssm（推薦）：**

```bat
nssm install cod3tool-server "C:\Cod3Tool\server\cod3tool-server.exe"
nssm set cod3tool-server AppDirectory "C:\Cod3Tool\server"
nssm set cod3tool-server AppParameters "-port 18443"
nssm set cod3tool-server AppStdout "C:\Cod3Tool\server\server.log"
nssm set cod3tool-server AppStderr "C:\Cod3Tool\server\server.err.log"
nssm set cod3tool-server Start SERVICE_AUTO_START
nssm start cod3tool-server
```

**Task Scheduler（開機啟動）：**

```bat
schtasks /create /tn "Cod3ToolServer" /tr "C:\Cod3Tool\server\cod3tool-server.exe -port 18443" /sc onstart /ru SYSTEM
```

### 5.2 重啟後自動恢復

- `data/devices.json` 持久化裝置註冊表（裝置 ID、名稱、host key、pairing token），
  每 30 秒自動存檔，正常關閉（SIGINT / SIGTERM）時也會存一次。
- 重啟後所有裝置 `online=false`；電腦端斷線重連、重新 `register` 後恢復 online，
  手機端會收到狀態廣播。
- **pairing token 不持久化**：重啟後進行中的配對會丟失，需要重新配對。這是預期行為。
  已配對成功的 pairing token（30 天有效）存在 devices.json 中，重啟後一鍵連線不受影響。

### 5.3 Log

- nssm 已內建 stdout / stderr 重定向（見上面 `AppStdout` / `AppStderr`）。
- 不用 nssm 時：`.\cod3tool-server.exe -port 18443 > server.log 2>&1`。
- 建議定期檢查 log 大小，避免無限成長。

## 6. 已知限制與風險

- **家裡電腦 / 網路一斷，所有人都連不上**：無法配對、無法連線（App 與電腦端會
  明確顯示「離線 / 連不上」並給建議，不會假裝連上）。這台電腦要長時間開著。
- **手機行動網路經 FRP 連線需部署後實測**：速度、延遲、流量限制都要實測確認。
- **FRP 免費版有流量 / 速度限制**：大檔案傳輸（經中繼）可能很慢，Phase 0 要實測
  並記錄結果。
- 中繼資料雖經 FRP 轉發，但 SSH 通道內加密，FRP 與中繼都看不到內容。

## 7. 排錯

| 症狀 | 可能原因 | 處理 |
|---|---|---|
| 手機 / 電腦端完全連不上 | frpc 沒在跑、frpc 連不上 FRP 節點、Windows 防火牆擋了 18443、信令端沒在跑 | 確認 frpc 與信令端都在跑；本機 `wscat -c ws://127.0.0.1:18443/ws` 測試；檢查防火牆；看 frpc log |
| 配對失敗「code not found or expired」 | 配對碼 5 分鐘過期、碼打錯、碼已被使用（一次性） | 在電腦端重新產生配對碼再掃 |
| 配對失敗「too many attempts」 | 同一 IP 猜錯 5 次，碼已作廢 | 重新產生配對碼；若是誤觸發，等 5 分鐘限流窗口過期 |
| TLS 錯誤（憑證 / SNI） | 憑證 CN/SAN 與 `chung-cht1.taiwanfrp.me` 對不上、模式 (a)/(b) 設定不一致 | 確認 TLS 終結在哪一端；憑證 SAN 含該網域；手機端一律 WSS |
| 限流行為異常（全被擋 / 全放行） | PPv2 真實 IP 解析不到，退回全域限流 | 確認 FRP 隧道「顯示真實 IP」已開（v2）；查 server log 確認 IP 欄位 |
| 重啟後裝置顯示離線 | 電腦端尚未重連 register | 正常現象，電腦端重連後自動恢復 online |
