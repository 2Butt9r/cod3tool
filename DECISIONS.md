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

> **待 Phase 0 驗證**：`chung-cht1.taiwanfrp.me` 是 Taiwan FRP 的網域，TLS 憑證怎麼對上（https SNI 在家裡端 / https2http 在 frpc 端 / 公開端反代）尚未定；本 Phase 先在本機驗證信令端支援 WSS + Proxy Protocol v2 + TLS，實際 FRP 模式與憑證位置於部署時寫回本檔。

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

## 9. 待實機 / 部署驗證的風險（不卡 Phase）
- NIOSSH / SwiftTerm 2.0 的 API 細節：本機無法編 iOS，首次 CI 才知，失敗讀 log 修。
- FRP 網域 TLS 憑證對法：部署時定，寫回 §3。
- `EmbeddedChannel` 橋接 NIOSSH 的 keepalive timer 需手動 `advanceTime`；v1 先靠中繼 heartbeat，SSH keepalive 可關。若有問題，備選是實作最小 NIO `Channel` 包裝 `URLSessionWebSocketTask`。
- 手機行動網路經 FRP 連到家裡信令：需家裡 frpc + 信令部署（Phase 1），本 Phase 先驗證信令端協議相容。
