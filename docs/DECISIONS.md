# DECISIONS.md — 架構與選型決策紀錄

> 每個選型決定都記錄：日期、選項、理由、影響。小事 Agent 自行決定並記錄；大事才問使用者（`rules.md §10.4`）。
> 與 `rules.md` 衝突時，以 `rules.md` 為準（`rules.md` 改動需經使用者同意）。

## 格式
`日期 | 決定 | 選項 | 理由 | 影響`

---

## 1. 專案身份
| 日期 | 決定 |
|---|---|
| 2026-12-13 | App 名稱 `Cod3Tool`，Bundle ID `com.butt9r.cod3tool`，iOS 17.0，iPhone only，SwiftUI App 生命週期，SPM 管理依賴 |

## 2. 技術棧（鎖死，來自 rules.md §2）
- 純 SwiftUI + Swift 5.9+，iOS 17+，iPhone only。
- 並行用 Swift Concurrency（async/await / Task / Actor）。
- 金鑰 / token / 密碼放 Keychain；主機清單 / 偏好放 UserDefaults 或 SwiftData（擇一，不混用）。
- 不混 Rust / C++ 寫業務邏輯；不包 code-server。

## 3. 連線 / 中繼（已決定）
| 日期 | 決定 | 選項 | 理由 |
|---|---|---|---|
| 2026-12-13 | v1 全部走 Taiwan FRP 中繼，不做 P2P 直連 | A: P2P 優先 / B: 全中繼 | 連線成功率最高、不用打洞 / UPnP；P2P 是未來優化 |
| 2026-12-13 | FRP 隧道：本地端口 18443、本地 IP 127.0.0.1、代理名稱 cod3tool；遠端 `chung-cht1.taiwanfrp.me:18443`（台中中華電信，TCP，KCP 開，顯示真實 IP 開） | — | 使用者已註冊完成，Agent 不自建 / 不另註冊 |
| 2026-12-13 | 信令 + 中繼部署在作者家裡電腦（不租 VPS），外網經 FRP 連入 | A: VPS / B: 家裡電腦 | 家裡已有 Minecraft server、長期開機、網路穩定 |
| 2026-12-13 | 信令端必須支援解析 **Proxy Protocol v2** 以拿真實 client IP 做限流；拿不到真實 IP 退回全域限流 | — | FRP「顯示真實IP」= proxy_protocol_version v2 |
| 2026-12-13 | 信令一律 WSS / HTTPS，禁止明文 WS、禁止 ATS 例外 | — | 安全 |

> **Phase 0 驗證結果（2026-12-14）**：`chung-cht1.taiwanfrp.me` DNS 解析 `114.41.10.45`，TCP 18443 可連（本機 Windows 實測 47 ms）；TLS 握手在本機端未完成（家裡 frpc 尚未部署，端口無 TLS 回應）。信令端已支援 `--cert/--key`（TLS）與 Proxy Protocol v2；實際 FRP 模式與憑證位置於 Phase 1 部署時定案並寫回本段。手機端一律 WSS，禁止明文 WS / ATS 例外。

## 4. iOS 依賴選型（Phase 0 spike 驗證）
| 用途 | 首選 | 備選 | 授權 | 狀態 |
|---|---|---|---|---|
| SSH / SFTP / PTY | **apple/swift-nio-ssh**（直接實作，不用 Citadel） | RuiNelson/SwiftSFTP；mplpl/mft（需先確認存在） | Apache-2.0 | **已定**：Citadel 的 `TCPTransport` 只支援 TCP socket，無法接入 WebSocket 中繼；NIOSSH 的 `NIOSSHHandler` 是 NIO `ChannelDuplexHandler<ByteBuffer>`，可放 `EmbeddedChannel` 橋接中繼。SFTP 協定在 `Cod3ToolSSH` 自訂實作（v3） |
| Terminal UI | migueldeicaza/SwiftTerm（只拿模擬器，不抄範例 SSH） | — | MIT | 驗證中 |
| 程式碼編輯器 | 自做 `UITextView` 包裝 + tree-sitter 高亮 | CodeEditApp/CodeEdit 的 CodeEditTextView（僅參考） | MIT（參考） | 已定（選項 A） |
| Markdown → HTML | 純 Swift 解析 / `AttributedString(markdown:)`，WKWebView 顯示 | — | — | 已定 |
| HTML 預覽 | WKWebView 沙箱 | — | — | 已定 |
| GitHub API | 直接 `URLSession` 呼叫 REST，不引第三方 SDK | — | — | 已定 |

> **授權紅線**：不複製 blinksh/blink（GPL-3.0）程式碼；不散佈 Microsoft 專有 VS Code Server。

## 5. 電腦端（Desktop Agent，Windows v1）
| 日期 | 決定 | 選項 | 理由 |
|---|---|---|---|
| 2026-12-13 | 語言 C# / .NET（本機 .NET SDK 10.0.201） | — | 已決定 |
| 2026-12-13 | 系統匣常駐、開機自启、顯示 QR / 6 位碼、提供本機檔案 / Terminal / Git 服務 | — | 已決定 |
| 2026-12-13 | 內含本機 SSH / SFTP server，只綁 localhost，不用手動開 Windows OpenSSH、不用開 port | — | 已決定（選項 A） |
| 2026-12-13 | 電腦端不含信令 / 中繼（信令 + 中繼只有作者家裡那台跑） | A: 內含 / B: 分離 | 分離（選項 A）：給別人裝的只有電腦端 |

> **已定（2026-12-13）**：.NET 端 SSH + SFTP server 用 **ApacheMinaSSHD**（NuGet `Apache.SSHD`），只綁 `127.0.0.1`。ApacheMinaSSHD 是成熟的 SSH server 套件，支援 SFTP subsystem、PTY、shell。`SSH.NET` 只有客戶端、沒有 server，不適用。

## 6. 後端（信令 + 中繼）
| 日期 | 決定 |
|---|---|
| 2026-12-13 | 語言 Go；單一端口 18443 承載信令 / 配對 / 中繼，靠裝置 ID 分辨使用者 |
| 2026-12-13 | 路由：`/ws` 信令（JSON：裝置註冊、配對、狀態）、`/relay` 中繼（binary frame 橋接） |
| 2026-12-13 | 配對：電腦端註冊時產生 6 位碼（5 分鐘過期）；手機端送碼 + 公鑰，伺服器比對、建立 pairing token、綁定裝置金鑰、通知電腦端「允許 / 拒絕」 |
| 2026-12-13 | 中繼：手機和電腦端各開 `/relay?token=...` WebSocket，伺服器橋接 binary frame（SSH 已加密） |
| 2026-12-13 | 持久化：裝置註冊表存 JSON 檔（`data/devices.json`），重啟後恢復 |
| 2026-12-13 | 限流：配對碼猜錯 5 次作廢；用 Proxy Protocol v2 真實 IP 限流 |
| 2026-12-13 | TLS：`--cert` / `--key` flag；沒提供就明文 WS（僅本機測試）；實際 FRP 模式與憑證位置部署時寫回 §3 |

## 7. 專案建置 / CI
| 日期 | 決定 | 選項 | 理由 | 影響 |
|---|---|---|---|---|
| 2026-12-13 | iOS 用 **XcodeGen** 在 CI 產生 `.xcodeproj`（`project.yml` 為來源，不 commit 產生的工程） | A: 手寫 pbxproj / B: XcodeGen | SPM 依賴用 XcodeGen 較不易出錯；CI `brew install xcodegen` | `.gitignore` 忽略 `*.xcodeproj`；CI 多一步 generate |
| 2026-12-13 | iOS 驗證全走 CI（本機 Windows 無 Swift / Xcode） | — | 環境限制 | Spike 1/2/3/6/7 的「可跑」以 CI 編譯 + 測試 target 為證據 |
| 2026-12-13 | iOS 用 `build-for-testing`（不用 `archive`）產 unsigned IPA | — | 不需簽署 | CI 打包 Payload 成 IPA |
| 2026-12-13 | 後端本機測試需本機安裝 Go | — | 環境限制 | act 階段本機裝 Go |

## 8. 編輯 / 分頁（已決定，Phase 4 用）
| 日期 | 決定 |
|---|---|
| 2026-12-13 | 一般檔案 `EditorTab`；大檔案分段編輯 `ChunkedEditorTab`，一段預設 256 KB |
| 2026-12-13 | 高亮混合：小檔案 / 正在打的那段手機端算；大檔案（> 200 KB）電腦端先算可見段顏色再傳 |
| 2026-12-13 | 存檔衝突只給「覆蓋 / 另存新檔」；另存檔名不能同原檔 |
| 2026-12-13 | 分段存檔：手機只送改過的段，電腦端串流重組暫存檔、衝突檢查後原子取代；改長 / 改短不可照原 offset 覆寫蓋後段 |

## 9. 授權稽核（Spike 7，2026-12-14）
| 套件 | 授權 | 可接受？ | 備註 |
|---|---|---|---|
| apple/swift-nio-ssh | Apache-2.0 | ✅ | SSH/SFTP/PTY 核心 |
| apple/swift-nio | Apache-2.0 | ✅ | NIO 基礎庫 |
| migueldeicaza/SwiftTerm | MIT | ✅ | Terminal 模擬器 |
| ApacheMinaSSHD.NET.Wrapper | Apache-2.0（MINA SSHD）+ LGPL-2.1（IKVM 包裝） | ✅ | 電腦端 SSH server；LGPL 僅影響 IKVM 層，不影響 Cod3Tool 本體 |
| QRCoder | MIT | ✅ | QR Code 產生 |
| gorilla/websocket | BSD-3-Clause | ✅ | Go 後端 WebSocket |
| tree-sitter（規劃中） | MIT | ✅ | Phase 4 語法高亮 |

> **結論**：全部依賴為 MIT / Apache-2.0 / BSD-3 / LGPL-2.1，無 GPL，可接受。LGPL-2.1（IKVM）僅在電腦端 .NET 層，不影響 iOS App 分發。

## 11. Phase 0 最終選型（驗收鎖定，2026-12-14）

> Phase 0 驗收要求：最終選型寫死。以下為各 spike 驗證後鎖定的選型；後續 Phase 不得再改，要改必須新增決定條目並說明理由。

| 項目 | 最終選型 | 依據 |
|---|---|---|
| SSH / SFTP / PTY（iOS） | apple/swift-nio-ssh（NIOSSHHandler 放 EmbeddedChannel 橋接中繼）＋ Cod3ToolSSH 自訂 SFTP v3 實作 | Spike 1/2；Citadel TCPTransport 無法接 WebSocket 中繼（§4） |
| Terminal UI（iOS） | migueldeicaza/SwiftTerm 2.0（TerminalView 模擬器）＋ TerminalSession（NIOSSH shell channel） | Spike 3 |
| 程式碼編輯器（iOS） | 自做 UITextView 包裝（UIViewRepresentable）＋ tree-sitter 語法高亮（混合做法：小檔案手機端算、大檔案電腦端算可見段） | §4、§8 |
| 自訂鍵盤（iOS） | 純 SwiftUI（不用系統鍵盤擴充、不申請全取用權限），inputView 接入 | Spike 6 |
| 信令 / 中繼伺服器 | Go，單一端口 18443（/ws 信令 JSON、/relay 二元橋接），部署在作者家裡電腦，外網經 Taiwan FRP（`chung-cht1.taiwanfrp.me:18443`），Proxy Protocol v2 真實 IP 限流，WSS/HTTPS 禁止明文 | Spike 4、§3、§6 |
| 配對方案 | 6 位數字碼（一次有效、5 分鐘過期、猜錯 5 次作廢）＋ QR Code（cod3tool://pair?code=...&host=...）；裝置公鑰 ed25519；綁定持久化 JSON（電腦端 devices.json、伺服器 data/devices.json）；iOS 端金鑰放 Keychain | Spike 4/5、§6 |
| 電腦端平台順序 | Windows v1（C# / .NET 10 WinForms 系統匣常駐），macOS 為未來項目（使用者無 Mac 無法自測） | §5 |
| 電腦端 SSH server | ApacheMinaSSHD.NET.Wrapper（Apache MINA SSHD），綁 127.0.0.1、ed25519 host key、publickey auth（user cod3）、SFTP root jail、shell/exec | Spike 5、§5 |
| 後端語言 | Go（Phase 0 預設，已驗證 go build + go vet 通過） | Spike 4 |

## 12. 待實機 / 部署驗證的風險（不卡 Phase）
- NIOSSH / SwiftTerm 2.0 的 API 細節：本機無法編 iOS，首次 CI 才知，失敗讀 log 修。
- FRP 網域 TLS 憑證對法：部署時定，寫回 §3。
- `EmbeddedChannel` 橋接 NIOSSH 的 keepalive timer 需手動 `advanceTime`；v1 先靠中繼 heartbeat，SSH keepalive 可關。若有問題，備選是實作最小 NIO `Channel` 包裝 `URLSessionWebSocketTask`。
- 手機行動網路經 FRP 連到家裡信令：需家裡 frpc + 信令部署（Phase 1），本 Phase 先驗證信令端協議相容。
- 本機建置證據（2026-12-14）：Cod3ToolSignaling `go build ./...` + `go vet ./...` 0 錯；Cod3ToolAgent.App `dotnet build -c Release` 0 警告 0 錯誤；iOS（SPM 包 + XcodeGen 工程）本機無 Swift 工具鏈，以 CI（spm.yml / ios.yml）首次里程碑 push 為證據。

## 13. Phase 0 預設（已驗證，2026-12-14）

> todo.md「Phase 0 預設」條目：Agent 自己驗證、要改寫進本檔。以下為已驗證並鎖定的預設值。

| 預設 | 值 | 備註 |
|---|---|---|
| 分段編輯一段大小 | 256 KB | §8 已定，Phase 4 用 |
| 工具列 `...`（編輯器） | 剪下、全選、縮排、取消縮排 | Phase 3 實作 |
| 工具列 `...`（Terminal） | `Ctrl+D`、Ctrl | Phase 3 實作 |
| `#+=` 第二層符號 | `? ! ' % ^ ~ ` \| \\` | Phase 3 實作 |
| 後端語言 | Go | §6、Spike 4 |
| 信令伺服器部署 | 使用者家裡電腦（不租 VPS） | §3 |

## 14. 後端安全模型（Phase 1，2026-12-14）

> todo「後端安全」：只存裝置 ID、公開金鑰、裝置名稱、上線狀態；不存檔案內容、密碼、私鑰；中繼只轉發 SSH 加密後的資料，看不到明文。

**後端（Cod3ToolSignaling）存什麼**：
| 欄位 | 說明 |
|---|---|
| 裝置 ID | 電腦端 / 手機端的穩定 ID |
| 公開金鑰（hostKey） | 電腦端 SSH host 公鑰（OpenSSH 格式，`ssh-ed25519 ...`）。僅公鑰，讓手機端可驗證配對對象與 QR 上看到的公鑰一致 |
| 裝置名稱 | 電腦端註冊的 name |
| 上線狀態 | online / lastSeen |

**後端絕不存**：檔案內容、密碼、SSH 私鑰、pairing token 以外的任何機密。pairing code / token 是短期憑證（code 5 分鐘過期、一次有效；token 30 天），token 不持久化（重啟即失效，需重新配對）。

**中繼（/relay）安全**：只橋接兩端之間已 SSH 加密的 binary frame，伺服器看不到明文（SSH 端對端加密）。relay 只按 pairing token 配對兩端，不做任何內容解析。

**金鑰分層**：
- 電腦端 SSH host key（ed25519）：識別電腦端，公開金鑰存後端 + 印在 QR。
- 配對綁定：手機端持有 pairing token 才能開 /relay。
- 檔案 / Terminal 內容：全程 SSH 加密，後端與中繼皆不可見。

> **本機證據（2026-12-14）**：`Device` 結構僅含 ID / Name / OS / Version / HostKey / Online / LastSeen，無密碼 / 私鑰 / 檔案內容欄位；`/relay` 只轉發 frame。go build + go vet + go test（store 8 項）通過，其中 `TestPersistenceContainsNoSensitiveFields` 用 whitelist 斷言持久化的 `devices.json` 只含允許欄位、且整檔不含 password / private key / secret / file content 字串，把「不存敏感資料」變成可執行、可回歸的測試。

## 15. 電腦端 Phase 1 實作決策（2026-12-14）
> Phase 1 電腦端：斷線重連、系統匣、配對 token 持久化、單例。

| 決策 | 選擇 | 理由 |
|---|---|---|
| 信令重連 | 指數退避 2 → 5 → 10 → 30 秒、上限 30 秒；斷線後背景自動重連，不問使用者 | rules.md §1.7：連上就好，不假裝還連著 |
| 重連中通知 | `SignalingClient.Reconnecting` 事件，每次 backoff 迭代都觸發，MainForm 顯示「信令：重新連線中…」 | 持續回饋，避免 UI 停在假上線狀態 |
| 取消結構 | `_lifespanCts`（物件生命期，readonly）+ `_sessionCts`（每次連線重建） | `DisconnectAsync` 只取消目前 session；`DisposeAsync` 才取消並釋放兩者 |
| 系統匣 | `NotifyIcon` + 「顯示主視窗 / 離開」選單；關窗 = 收進系統匣，只有系統匣「離開」才結束程序 | rules.md §1.5：系統匣常駐程式 |
| 單例 | `Local\Cod3ToolAgent` Mutex；第二個執行個體彈提示後直接退出 | 本機 SSH port 只能被一個程序綁定 |
| 配對 token | `PairingResult` 第 4 參為 token；`action == "approved"` 時 MainForm 呼叫 `PairingService.BindToken(phoneId, token)` 持久化到 devices.json | 支援一鍵連線；與 §14「token 不持久化在後端」一致——後端重啟 token 失效時手機重新配對即可 |
| 防火牆 | 電腦端只有 outbound WSS 連線，Windows 預設允許 outbound，不會彈防火牆提示、也不需要手動設定 | rules.md §1.6 要求「不用手動設定防火牆」自然滿足 |

## 16. 電腦端服務通道（Phase 1，2026-12-14 定案）

> todo「電腦端服務」卡住的原因：檔案 / Terminal 在 Spike 5 已完成，Git 服務範圍未定，Agent 反覆思考要不要另做一套服務。以下定案，後續 Phase 直接照做，不要再重新設計。

**不另做 RPC 服務、不開新 port、不用 Windows OpenSSH。** 三種服務全部走電腦端內含的本機 SSH server（ApacheMinaSSHD，綁 `127.0.0.1`，Spike 5 已完成）：

| 服務 | 通道 | 說明 |
|---|---|---|
| 檔案 | SFTP subsystem | root jail 在使用者選的 workspace 資料夾；list/read/write/mkdir/rename/delete/stat |
| Terminal | shell channel + PTY | 一個 Terminal 分頁 = 一個 shell session；resize 走 window-change |
| Git | exec channel | 在 workspace 目錄跑電腦上的 `git` CLI（`git status` / `commit` / `push` 等），stdout/stderr/exit code 回傳手機端；不自己實作 Git 協定 |

- Phase 1 只需驗證 exec channel 能跑 `git --version` 與 workspace 內 `git status --porcelain`（併入 Phase 1 驗收）。
- Git 的 UI、commit 檔案勾選、branch 切換、push/pull、GitHub Actions 全部在 Phase 7，Phase 1 不要提前做。
- 搜尋與大檔案高亮之後也走同一條 SSH 連線的 exec channel（audit Q7 已定），不要另開協定。

## 17. 信令協定契約（Phase 1，2026-12-14 補寫，照 Spike 4 已實作的 server）

> 手機端照這張表實作，不要自己發明訊息格式；與 server 程式碼不一致時以 server 為準並回寫本節。

| 訊息 | 方向 | 內容 |
|---|---|---|
| `register` | 電腦端 → server | 裝置 ID、名稱、host 公鑰；server 回 6 位配對碼（5 分鐘過期） |
| `pairingRequest` | 手機端 → server | 6 位碼、手機裝置 ID、名稱、公鑰 |
| `pairingDecision` | 電腦端 → server → 手機端 | approved（附 pairing token）/ rejected；approved 後配對碼立即作廢 |
| `heartbeat` | 雙向 | 維持上線狀態 |
| `/relay?token=...` | 手機端 + 電腦端 | 二元 WebSocket，橋接 SSH 加密資料 |

- QR 內容：`cod3tool://pair?code=<6位碼>&host=chung-cht1.taiwanfrp.me:18443`
- 配對碼猜錯 5 次作廢；token 後端不持久化（§14），server 重啟後手機重新配對。
- 手機端錯誤一律中文人話 + 重試，不丟錯誤碼（rules.md 連線錯誤處理）。

## 18. SmartScreen 與版本不一致（2026-12-14 預設，可再改）

- v1 電腦端不買 Windows 簽章憑證（年費，使用者多了再說）。未簽章程式首次執行會被 SmartScreen 擋（「Windows 已保護您的電腦」），安裝說明固定寫兩步：「更多資訊」→「仍要執行」，接著防火牆「允許」。
- 配對/連線握手交換協定版本號（整數，從 1 開始）；不相容時顯示「手機端太舊，請更新 App」或「電腦端太舊，請更新電腦端」，不要只顯示連線失敗。電腦端要有檢查更新入口。

## 19. TLS 名稱（待使用者提供名稱，規格先備好）

- `chung-cht1.taiwanfrp.me` 是 Taiwan FRP 的網域，申請不到 iPhone 信任的憑證；TCP 代理不做 TLS 終止。
- 解法：使用者本人註冊免費 DuckDNS 名稱（或用自有網域 CNAME），App 改連 `wss://<名稱>:18443`，家裡信令端用 Let's Encrypt DNS-01 申請憑證（TXT 驗證，不需開 80 port），自動續期。
- DuckDNS 是指向 IP 不是 CNAME：家裡要跑小更新程式，定期查 `chung-cht1.taiwanfrp.me` 的 IP 並同步到 DuckDNS。Agent 在使用者提供名稱後實作，不要自行註冊任何服務。
- 在名稱定案前，信令端 `--cert/--key` 先空著本機測試；禁止改明文 WS、禁止 ATS 例外、禁止自簽憑證硬連。

## 19. App 測試目標補建（2026-12-15）

- project.yml 引用 Tests/Cod3ToolAppTests 與 Tests/Cod3ToolAppUITests 但目錄不存在，xcodegen 可能失敗。補建兩目錄：AppTests 放 PairingTokenStore 單元測試（配對 2/3 的存 token 步驟），UITests 放啟動 + 「新增電腦」按鈕煙霧測試。

## 20. iPhone 電腦列表（配對 3/3）實作決策（2026-12-15）

- `SignalingClient` 與 `RelayClient` 各加 `setOnEvent(_:)` 方法（actor 隔離的 handler 指派），呼叫端一律 `Task { await client.setOnEvent {...}; await client.connect() }`，避免 `await client.onEvent = ...` 的非法語法。
- 配對成功後的新電腦由 `HostsScreen` 在 pairing sheet `onDismiss` 時呼叫 `vm.reload()` 從 `PairedHostStore` 重新載入（roster 只更新既有列，不會新增）。
- 解除綁定加 `confirmationDialog` 確認（swipe 觸發）；`unbindAck.ok` 或 relay 4001 時立即移除 host + token 並關掉該 host 的 relay。


## 21. 主畫面流程 1/2 實作決策（2026-12-15）

- 主畫面設定按鍵先以 SettingsScreen 佔位（§4.5 六個分節列「稍後加入」），完整設定內容屬「設定畫面」todo 項目；點電腦連線成功（relay opened）後 push 到最小 SessionScreen（已連線狀態 + 斷開），選資料夾留給主畫面流程 2/2。Host 加 Hashable 以支援 navigationDestination(item:)。

## 22. 主畫面流程 2/2（連線後選資料夾）實作決策（2026-12-16）

- `SessionScreen` 改寫為 4 階段 `SessionViewModel`（.connecting → .failed → .pickFolder → .ready(root)）；relay 已由 `HostsViewModel` 開好，`RelayTransport.connect()` 走 handoff 分支（只裝 frame handler，不重開 socket）。
- `HostsViewModel.relay` 以 `private(set)` 暴露，`Pairing/HostsScreen` 在 `navigationDestination` 傳給 `SessionScreen(host:relay:onDisconnect:)`；relay 為 nil 時顯示「連線已中斷」。
- workspace root 以 `WorkspaceStore` 依 host 持久化（lastRoot + 最近 8 個）；每次連線都顯示資料夾 picker（startPath = lastRoot ?? "/"），換地方回主畫面重新連線再選；picker 只列子目錄、無「..」（SFTP 根即 agent 的 jail）。
- `SessionScreen.onDisappear` 呼叫 `vm.disconnect()`，防止 pop 返回時 SSH 堆疊洩漏；「斷開連線」按鈕先 `vm.disconnect()` 再 `onDisconnect()`（`HostsViewModel` 清 relay + connectedHost 並 pop）。
- 無本機 Swift 工具鏈，編譯與測試以 CI（ios.yml）為準。
- spm.yml 的 `ubuntu-latest` 已漂移到 26.04，`swift-actions/setup-swift@v2` 不支援（2026-12-15 16:15 UTC 首次失敗，與本次程式碼無關）；已改 pin `ubuntu-24.04`，留待下一個 push 時段（1 小時規則）隨下一筆 commit 一起 push。
