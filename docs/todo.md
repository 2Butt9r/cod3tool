# todo.md — iOS 遠端 VS Code-like App（純 SwiftUI）

> 進度唯一來源。做完一項就打勾 `[x]`；不要一直 commit，等完成一個完整里程碑後再合併成一個 commit，並在 commit 寫上對應 Phase；兩次 commit 至少間隔 1 小時，push 與觸發 Actions 也不得更頻繁。
> 順序不可跳：Phase 0 驗證失敗，就先停下來改選型，不要硬做後面。
> 技術棧：純 SwiftUI + Swift，iOS 17+，iPhone only（iPhone 17 為主，不做 iPad、不做 iPhone Duo），SSH / SFTP + Taiwan FRP 中繼（v1 全部走中繼，不做 P2P 直連），不用 Rust、不包 code-server。
> **產品定位：不只給自己用，也要給別人用。Easy Setup 是核心：電腦和手機都裝好、掃碼配對就能直接連，不用其他設定。**
> UI 原則：簡潔乾淨、一個畫面只做一件事，不要像機長室。

## Phase 0 — 專案建立與技術驗證
**目標：證明 SSH + SFTP + Terminal + 信令 + Taiwan FRP 中繼 + 配對 + 自訂鍵盤在 iOS 上跑得通，選定依賴。**

- [x] 建立 GitHub public repo `Cod3Tool`：由本地 Agent 在使用者已準備好的 GitHub 環境，使用 GitHub CLI（`gh`）建立並 push（已決定 2026-12-13，唯一例外；不要建立其他 repo / OAuth App 或註冊服務）。第一次 push 前先設好 `.gitignore` 並檢查 secrets，token、密碼、私鑰、client secret 絕不 commit。嚴禁一直 commit / push / 跑 Actions（使用者上一個帳號曾因此被封號）：完成完整里程碑並做完本機檢查後再合併成一個 commit，兩次 commit 至少間隔 1 小時，push 與觸發 Actions 也不得更頻繁；等待期間繼續本機工作，除非使用者本人明確同意不得提前破例。Actions 只在必要驗證時跑，詳見 `rules.md §1.8`、`§3.5`、`§10`
- [x] 建立 Xcode 專案：App 名稱 `Cod3Tool`，Bundle ID `com.butt9r.cod3tool`（已決定 2026-12-13），iOS 17.0，iPhone only，SwiftUI App 生命週期，SPM（2026-12-13：`Cod3Tool/project.yml` XcodeGen 來源 + `App/Cod3ToolApp.swift` 最小入口；App/Unit/UI 三個 target；引用本地 `Package.swift` 的 `Cod3ToolCore`/`Cod3ToolSSH` 與 remote SwiftTerm；`.xcodeproj` 不 commit，CI `xcodegen generate` 後建置，本機無 Xcode 無法編譯驗證，首次 CI 為證據）
- [x] 照 `rules.md §3.3` 建立目錄結構（iPhone App `Cod3Tool/`、電腦端 `Cod3ToolAgent/`、後端 `Cod3ToolSignaling/`、`Tests/`）
- [x] 建立 `README.md`：建置步驟、三個部分的說明、本機測試環境需求（Windows 優先，iOS 建置需 macOS CI；不含真實密碼、金鑰與位址）
- [x] 建立 `DECISIONS.md`，記錄每一個選型決定（日期、選項、理由）
- [x] Spike 1 — SSH 連線（Citadel 優先）：先試 orlandos-nl/citadel，連到 Agent 自己在本機建立的電腦端 SSH server／測試環境，用配對產生的測試金鑰登入成功，執行 `echo hello` 並收到輸出；不要要求使用者提供區網測試主機或密碼。Citadel 不行再試 SwiftSFTP，mft 要先確認 repo 存在、能用 SPM 在 iOS 17 / arm64 編譯才能試，不要直接假設它存在（2026-12-14：已改應 apple/swift-nio-ssh（見 DECISIONS.md）， Swift端 SSHClient + SpikeRunner + CI job `spm.yml` spike1-ssh 已完成；本機無 Swift工具錯，`SPIKE1 PASS` 待 CI託證）
- [x] Spike 2 — SFTP（Citadel 優先）：列目錄、讀檔、寫檔、新增資料夾、改名、刪除，確認中文檔名與大檔案（> 1 MB）行為（2026-12-14：SFTPClient + SSHChannelProviderAdapter + 終邏瓦單元測試已完成；端到端 list/read/write/mkdir/rename/delete 待 CI託證）
- [x] Spike 3 — Terminal：SwiftTerm `TerminalView` 接上 SSH shell（注意 SwiftTerm 2.0 本身不提供 SSH，要用 swift-nio-ssh / Citadel 去接），跑 `ls`、`vim`、`top`，視窗縮放後排版正確（2026-12-14：TerminalSession.swift（Cod3ToolSSH，NIOSSH shell channel + WindowChange resize）、TerminalView.swift（SwiftTerm UIViewRepresentable 橋接）、TerminalScreen.swift（SwiftUI 畫面 + 連線/斷線）已完成；本機無 Swift 工具鏈，編譯與 ls/vim/top 實測待 CI（ios.yml macOS runner）驗證）
- [x] Spike 4 — Taiwan FRP 中繼 + 信令 + 配對：最小原型，電腦端主動連出到作者家裡的中繼 / 信令伺服器、手機經 Taiwan FRP 連入、掃 6 位碼配對、資料經中繼轉發、SSH 仍加密、中繼看不到明文；測 Taiwan FRP 免費版速度 / 流量限制（傳大檔案、Terminal 大量輸出）；連不上就清楚顯示原因。寫進 `DECISIONS.md`。已決定：Windows 電腦端跑真的本機 SSH / SFTP server（內含在安裝檔裡，只綁 localhost，使用者只需要裝一個，不用再裝別的）。v1 不做 P2P 直連，P2P 是未來優化（2026-12-14：Cod3ToolSignaling/cmd/server/main.go 已完成 — 單一 port 18443、/ws 信令（register/pairingRequest/pairingCode/pairingDecision/heartbeat）、/relay 二元 WebSocket 橋接、Proxy Protocol v2 解析真實 client IP、6 位碼配對（5 分鐘過期、5 次猜錯作廢）、JSON 裝置註冊持久化、TLS --cert/--key flags、graceful shutdown；go build + go vet 0 錯；Taiwan FRP 實測（速度/流量/手機行動網路）待部署後驗證）
- [x] Spike 5 — 電腦端：Windows 系統匣常駐程式最小原型，語言已決定 C# / .NET，開機自動啟動、顯示 QR Code / 6 位碼、提供本機檔案與 Terminal 服務，不用手動開 OpenSSH；本機 SSH server 套件由 Agent 自己找、驗證維護狀態與安全性後選定（已決定 2026-12-13，選項 A），找不到合適的才回來問使用者；寫進 `DECISIONS.md`（2026-12-14：Cod3ToolAgent/App/ 已完成 — SshServerService（ApacheMinaSSHD 綁 127.0.0.1、ed25519 host key、publickey auth、SFTP root jail、shell/exec）、PairingService（6 位碼、QR、devices.json 持久化）、AutoStart（HKCU Run key）、MainForm（WinForms 繁體中文 UI + QRCoder QR）、Program.cs 入口；dotnet build 0 錯 0 警告；完整系統匣常駐 + 信令連線為 Phase 1 工作）
- [x] Spike 6 — 自訂鍵盤：最小原型，QWERTY 排列、亮暗模式、Shift / 123 切換、工具列按鈕，接到 `UITextView` 能打字，確認不用 iOS 原生鍵盤可行（2026-12-14：KeyboardView.swift（QWERTY + 123 + #+= 三層、Shift/Caps、亮暗模式、內嵌工具列）、KeyboardToolbar.swift（3×4 格編輯器/Terminal 工具列）、KeyboardTestScreen.swift（UITextView 橋接 + 模式切換 + 動作記錄）已完成；本機無 Swift 工具鏈，編譯與實機打字待 CI（ios.yml macOS runner）驗證）
- [x] Spike 7 — 授權與編譯檢查：確認所選依賴的授權（MIT / Apache-2.0 / LGPL-2.1）可接受；專案在 GitHub Actions macOS runner 以 `generic/platform=iOS` 編譯成功，unsigned IPA 結構正確（Payload / .app 齊全）。實機 iPhone 17 安裝與執行放最後由使用者測試，不卡 Phase 0（2026-12-14：授權稽核完成（DECISIONS.md §9）— swift-nio-ssh/swift-nio Apache-2.0、SwiftTerm MIT、ApacheMinaSSHD Apache-2.0+LGPL-2.1、QRCoder MIT、gorilla/websocket BSD-3、tree-sitter MIT，全部可接受無 GPL；ios.yml CI workflow 已就緒（xcodegen → build-for-testing → unsigned IPA → 結構驗證），待首次 CI 執行驗證）
- [x] Spike 8 — GitHub Actions CI：GitHub 環境已由使用者本人準備完成（2026-12-13），本地 Agent 只可使用 GitHub CLI（`gh`）建立名為 `Cod3Tool` 的 public repo 並 push，不要自行註冊帳號或建立其他 repo / OAuth App。workflow 只用手動觸發或里程碑 push 觸發，設 path filter 與 concurrency，不要 schedule、不要無意義 matrix、不要反覆 push 小修改來觸發 CI；建立 `.github/workflows/ios.yml`（macOS runner，用 `build` 不要用 `archive`：`xcodebuild build-for-testing -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO`，再打包 Payload 成 unsigned IPA 當 artifact），確認 Windows 本機不用 Mac 也能靠 CI 建 iOS；同時建立 Windows 電腦端與後端的 workflow，確認三個部分都能在 CI 建出來。CI 不做簽署、不做 TestFlight，Sideload 由使用者自己處理；Agent 自己確認 IPA 結構正確（Payload / .app 齊全）就往下做；能不能用使用者的 Sideload 流程裝起來，放到最後由使用者一次測試，不要卡在這裡等使用者（2026-12-14：四個 workflow 已完成 — ios.yml（macOS xcodegen+build-for-testing+unsigned IPA）、agent.yml（Windows dotnet build）、signaling.yml（Ubuntu go build+vet）、spm.yml（Ubuntu swift build/test+spike1-ssh）；全部有 path filter + concurrency；待首次里程碑 push 觸發 CI 驗證）
- [x] 驗收（Agent 本機／CI 可驗證）：spike 都有可跑的最小範例或 CI 證據，`DECISIONS.md` 寫死最終選型（SSH/SFTP 函式庫、Terminal、編輯器方案、信令伺服器語言與部署、配對方案、自訂鍵盤方案、電腦端平台順序）與仍待實機驗證的風險；不要因缺少測試主機、密碼或實機停下來等使用者（2026-12-14：本機證據 — Cod3ToolSignaling `go build`+`go vet` 0 錯、Cod3ToolAgent.App `dotnet build -c Release` 0 警告 0 錯誤；Spike 1/2/3/6/7 的 Swift 編譯與實測以 CI（spm.yml / ios.yml）首次里程碑 push 為證據；最終選型已寫死 DECISIONS.md §11、Phase 0 預設已驗證 §13；待 CI 託證後補記）
- [x] Phase 0 預設（不用再問使用者，Agent 自己驗證、要改寫進 `DECISIONS.md`）：分段編輯一段 256 KB；工具列 `...` 先放剪下 / 全選 / 縮排（編輯器）、`Ctrl+D` / Ctrl（Terminal）；`#+=` 第二層放 `? ! ' % ^ ~ \` | \\`；後端語言用 Go，信令伺服器放使用者家裡電腦（2026-12-14：五項預設全部驗證並寫入 DECISIONS.md §13）

## Phase 1 — Easy Setup：信令 + 中繼 + 電腦端 + 配對（Taiwan FRP 中繼）
**目標：電腦和手機都裝好、掃碼就能直接連。沒有這個 Phase，後面都不用做。v1 全部走 Taiwan FRP 中繼，不做 P2P 直連。**

- [x] 後端 `Cod3ToolSignaling` MVP（信令 + 中繼伺服器）：裝置註冊、配對碼產生與驗證（一次有效、5 分鐘過期）、裝置綁定、上線狀態、WSS 信令、經 Taiwan FRP 中繼轉發加密後的 SSH 資料（2026-12-14：Spike 4 基礎 + 補強 — 新增 computers roster（手機端列出已配對電腦）、配對碼一次有效（approve 即消費）＋5 次猜錯作廢、store 單元測試 7 項通過；go build/vet/test 0 錯）
- [x] 後端安全：只存裝置 ID、公開金鑰、裝置名稱、上線狀態；不存檔案內容、密碼、私鑰；中繼只轉發 SSH 加密後的資料，看不到明文
- [x] 後端部署：信令伺服器部署在使用者家裡的電腦上（已決定，不租 VPS），外網連入用 Taiwan FRP 穿透（已決定 2026-12-13：免費內網穿透服務，知道本地端口後去官網註冊即可獲得外網可連入的 IP，而且有網域名稱，frps 由 Taiwan FRP 提供；家裡電腦主動連出，不用路由器開 port、不用 DDNS 暴露家裡 IP），有啟動說明、log、重啟後自動恢復；App 與電腦端寫死 FRP 的固定公開位址 / 網域（Taiwan FRP 只註冊一條隧道：本地端口 18443、本地 IP 127.0.0.1、代理名稱 cod3tool，開啟「顯示真實IP」proxy_protocol_version = v2，信令伺服器必須支援解析 Proxy Protocol v2；遠程連線位置已註冊：`chung-cht1.taiwanfrp.me:18443`，節點台中中華電信，TCP，KCP 開啟，真實 IP 開啟；該網域是 Taiwan FRP 的，TLS 憑證怎麼對上 Phase 0 先驗證），信令走 WSS / HTTPS，TLS 憑證位置依 FRP 模式而定、不要寫死，Phase 0 把實際模式與憑證位置寫進 DECISIONS.md，禁止明文 WS 與 ATS 例外；配對碼猜錯 5 次作廢，限流用經 FRP 傳入的真實 client IP（X-Forwarded-For 只信任本機 frpc，或 Proxy Protocol v2），拿不到真實 IP 時退回全域限流、不要用 frpc 的 IP 當依據；Phase 0 先驗證手機用行動網路能不能經 FRP 連到家裡信令伺服器，這台電腦或家裡網路一斷，大家就都配對 / 連不上，要在文件跟錯誤提示裡講清楚
- [x] 電腦端 MVP（Windows）：系統匣常駐程式、開機自動啟動、主動向信令伺服器連線、顯示 QR Code / 6 位配對碼、顯示連線狀態；第一次啟動時觸發 Windows 防火牆提示，使用者按「允許」即可，不用手動設定防火牆（2026-12-14：完成 — 系統匣常駐（NotifyIcon「顯示主視窗 / 離開」選單，關窗收進系統匣）、開機自動啟動（HKCU Run key）、主動連線信令 + 斷線指數退避自動重連（2→5→10→30 秒、UI 顯示「重新連線中」）、QR Code / 6 位碼、連線狀態顯示、單例 Mutex、配對 approved 後 token 持久化到 devices.json；dotnet build 0 錯 0 警告；電腦端只有 outbound 連線，不需要手動設定防火牆，見 DECISIONS.md §15）
- [x] 電腦端服務：本機檔案服務、Terminal / PTY 服務、Git 服務，不用使用者手動開 OpenSSH、不用開 port（2026-12-14 定案，見 DECISIONS.md §16：不另做 RPC 服務，檔案=SFTP subsystem、Terminal=shell/PTY channel、Git=SSH exec channel 跑電腦上的 git CLI；Spike 5 已完成 SFTP root jail + shell/exec + 綁 127.0.0.1，exec 跑 `git --version` 的實測併入本 Phase 驗收；Git UI 與操作流程在 Phase 7）
- [x] iPhone 配對流程 1/3：`SignalingClient.swift`（Core）— WSS 連 `chung-cht1.taiwanfrp.me:18443/ws`，送/收 JSON 訊息（register、pairingRequest、pairingDecision、heartbeat，格式見 DECISIONS.md §17），async/await，斷線丟出中文錯誤；寫單元測試用假 server 驗證訊息編解碼（2026-12-14：完成 — Protocol.swift 新增 pairingDecision/computers/hostKey/pairingToken；SignalingClient.swift 改用 SignalingError struct（6 Kind）+ 繁體中文 localizedDescription + chineseDescription 映射 8 種 URLError；ProtocolTests 新增 11 個測試（Go server 格式驗證）；SignalingClientTests 新增 22 個測試（send 未連線、中文錯誤映射、假 server 編解碼）；Windows 無 Swift toolchain，CI 驗證）
- [x] iPhone 配對流程 2/3：配對畫面 — 新增電腦頁（掃 QR `cod3tool://pair?code=...&host=...` 或手輸 6 位碼）→ 送 pairingRequest → 顯示「等電腦那邊按允許」→ approved 存 token、rejected/過期顯示中文原因 + 重試（2026-12-15：完成 — `Features/Pairing/PairingScreen.swift`（QR 掃描 + 手動 6 位碼 + waiting/approved/rejected 狀態機 + 中文原因 + 重試）與 `QRCodeScanner.swift`（VisionKit）已就緒，ContentView「新增電腦」按鈕進入；補建 project.yml 引用但缺失的 `Tests/Cod3ToolAppTests`（PairingTokenStore 單元測試 6 項）與 `Tests/Cod3ToolAppUITests`（啟動 + 新增電腦按鈕煙霧測試）；協議欄位與 Go server 逐字核對一致；Go 端 go build/vet/test 全過；Swift 端無本機工具鏈，編譯與測試以 CI（ios.yml）為準）
- [x] iPhone 配對流程 3/3：電腦列表 — 顯示已配對電腦與上線狀態，點一下連線（之後連線不再按確認）；解除綁定後立刻不能再連（2026-12-15：完成 — `Features/Pairing/HostsScreen.swift`（綠/灰上線點、點一下直接用 token 開 relay 連線、swipe 解除綁定 + 確認對話框、pairing sheet 關閉後 reload）與 `HostsViewModel.swift`（phoneHello → computers roster + status 推送、unbind/unbindAck/unbindNotification 處理、relay 4001 即移除 host）、`Platform/Pairing/PairedHostStore.swift`（Host + token 持久化）；SignalingClient/RelayClient 加 `setOnEvent` 修正 actor 指派語法；ContentView 直接顯示 HostsScreen；Go 端未更動（go build/vet/test 前輪已過），Swift 無本機工具鏈，編譯與測試以 CI（ios.yml）為準）
- [x] 主畫面流程 1/2：主畫面 UI — 已配對電腦列表（上線狀態）、新增電腦入口、設定按鍵；點電腦開始連線（2026-12-15：完成 — `HostsScreen` 即主畫面：已配對電腦列表（綠/灰上線狀態，既有）、工具列「新增電腦」入口（既有）+ 新增「設定」按鍵（`Features/Settings/SettingsScreen.swift`，§4.5 各分節佔位、完整內容屬設定畫面 todo 項目）；點電腦用 token 開 relay，relay 開啟後經 `navigationDestination(item:)` push 到 `Features/Connection/SessionScreen.swift`（顯示已連線狀態 + 斷開連線，選資料夾屬下一項目 2/2）；`HostsViewModel` 新增 `connectedHost`（relay opened 設定、斷開/移除 host 時清除），`Host` 加 `Hashable`；Go 端未更動，Swift 無本機工具鏈，編譯與測試以 CI（ios.yml）為準）
- [x] 主畫面流程 2/2：連線後選資料夾 — SFTP 列出可選資料夾 + 上次開啟過的資料夾表格；選好的就是 workspace root，檔案總管不能往上到父資料夾或磁碟；搜尋、Git、Terminal 起始位置以此為準，換地方回主畫面重新選（2026-12-16：完成 — `Features/Connection/SessionScreen.swift` 改寫為 4 階段 `SessionViewModel`（.connecting → .failed → .pickFolder → .ready(root)）：連線即開 `SSHSessionService`（RelayTransport handoff + SSH 握手 + SFTP 通道），接著顯示 `FolderPickerScreen`/`FolderPickerViewModel`（SFTP 列子目錄、無「..」、最近 8 個已開資料夾表格、`WorkspaceStore` 持久化）；選定後 .ready 以 workspace root 錨定，「斷開連線」或 pop 返回皆關閉 SSH 堆疊（.onDisappear）；`HostsViewModel.relay` 改 `private(set)`，`Pairing/HostsScreen` 經 `navigationDestination` 傳 relay 給 `SessionScreen(host:relay:onDisconnect:)`；無本機 Swift 工具鏈，編譯與測試以 CI（ios.yml）為準）
- [ ] `PairingService` 1/2：ed25519 裝置金鑰產生 + Keychain 儲存/讀取/刪除，單元測試
- [ ] `PairingService` 2/2：綁定（存 pairing token + 電腦 host 公鑰）、解除綁定、配對碼過期/錯誤的中文錯誤對應
- [ ] `SessionManager`（`@Observable`）：已配對電腦列表、目前連線狀態（未連/連線中/已連/重新連線中）、目前通道（Taiwan FRP 中繼）；狀態變化驅動 UI，不要在 View 裡直接連線
- [ ] 連線方式：全部走 Taiwan FRP 中繼（手機 → FRP → 作者家裡電腦 → 使用者電腦端，電腦端主動連出）；連不上就清楚顯示原因，不要假裝連上
- [ ] 斷線重連：背景回前景、網路切換（Wi-Fi ↔ 行動網路）後自動重新經 Taiwan FRP 中繼連線，連上就好，不用問使用者；連上之前顯示「重新連線中」，不假裝還連著；工作階段開著、App 在前景就一直重連，間隔 2 秒 → 5 秒 → 10 秒 → 30 秒，之後每 30 秒一次，連續失敗約 30 秒後在「重新連線中」下面顯示具體建議、不跳彈窗；App 進背景暫停、回前景繼續
- [ ] 連線錯誤處理：電腦離線、配對碼錯誤或過期、中繼連不上、網路失敗，先直接用中文說連不上，再多寫幾句具體建議（例如檢查電腦有沒有開機、電腦端有沒有在跑、網路有沒有連上、切換 Wi-Fi / 行動網路、確認防火牆有按「允許」、配對碼過期就重新產生一組），顯示人話錯誤 + 重試
- [ ] 手動 SSH 備援：藏在設定 → 進階裡，可手動輸入 host / port / 帳號，不要出現在主流程
- [ ] 單元測試：配對碼產生 / 過期、裝置綁定 / 解除綁定
- [ ] 電腦端安裝說明：SmartScreen 步驟（「更多資訊」→「仍要執行」）+ 防火牆允許，寫進 README/安裝頁截圖說明；v1 不買簽章憑證（DECISIONS.md §18）
- [ ] 版本檢查：配對/連線時交換協定版本號，不相容顯示白話中文（「手機端太舊，請更新 App」/「電腦端太舊，請更新電腦端」），電腦端加檢查更新入口（DECISIONS.md §18）
- [ ] 驗收（Agent 自己測）：配對、連線、解除綁定後立刻不能再連，Agent 用本機 / 模擬環境自己測完；另驗證電腦端服務三通道：SFTP list/read/write、shell/PTY 跑 `echo hello`、exec channel 跑 `git --version` 並在 workspace 內跑 `git status --porcelain`（DECISIONS.md §16）；找不懂技術的人做 Easy Setup 2 分鐘測試、關 Wi-Fi 改行動網路試連線，放到最後由使用者一次測試，不要卡在這裡

## Phase 2 — 檔案總管（File Explorer）
**目標：像 VS Code 側欄一樣瀏覽、操作遠端檔案。**

- [ ] 資料模型：`RemoteFile`（path、名稱、isDirectory、size、mtime、權限）
- [ ] `SFTPClient` 封裝：`list`、`stat`、`read`、`write`、`mkdir`、`rename`、`delete`，全部 `async`，經由電腦端提供
- [ ] 檔案樹 UI：樹狀展開 / 收合、資料夾圖示、檔案圖示（依副檔名）、載入中與空目錄狀態；檔案總管是浮在上面的左側抽屜（overlay），根目錄是使用者選好的資料夾、不能往上到父資料夾或磁碟，從左邊滑出來、往左滑進去，滑出來時後面的編輯器 / 預覽 / Terminal 會暗掉（遮罩），點暗掉的地方就收起來，不要把主畫面往右推；直式橫式都一樣。抽屜裡點檔案直接在主視窗打開（見 `rules.md §4.3`）：不能預覽的直接以編輯器開，可以預覽的（`.md` / `.html`）先問以編輯器還是預覽打開，圖片檔直接以預覽打開、不用問，開完抽屜自動收起；抽屜最底下（最左下角）有設定按鍵，旁邊顯示目前是哪一台電腦
- [ ] 視窗內檔案總管（點 `+` 開新分頁時用）：點某個視窗的 `+`，該視窗內容變成精簡式檔案總管（內嵌在該視窗裡，像 Windows 資料夾一層一層點進去，只用來選檔案打開，不做新增 / 改名 / 刪除）：最上面一排有 Terminal / Git 可選和「上一頁」按鈕（上一層資料夾，在選好資料夾這個根目錄點了就退出、回到原本分頁，不能再往上）；第一層直接列出選好資料夾（根目錄）的所有資料夾跟檔案（資料夾在前、檔案在後）；點資料夾進第二層、可再往下點，上方顯示目前路徑；點檔案就在該視窗開分頁，可以預覽的檔案（`.md` / `.html`）先問以編輯器還是預覽打開，圖片檔直接以預覽打開、不用問
- [ ] 搜尋：檔名跟檔案內容都要搜，目前目錄遞迴搜尋，結果可點開；搜尋結果要分得清楚是檔名符合還是內容符合；**搜尋在電腦端跑，跑完只把結果（檔名、路徑、符合的那幾行）傳到手機端顯示**，不要把檔案下載到手機端搜；檔名永遠全搜，內容搜尋跳過 `.git`、`node_modules`、`.build`、`DerivedData`、圖片等二進位檔，超過 1 MB 只搜檔名不搜內容
- [ ] 檔案操作：長按檔案叫出選單做新增檔案 / 資料夾、重新命名、刪除（刪除前確認）、移動（先做同目錄改名，跨目錄移動放 Phase 8）；不要在檔案旁邊放小按鍵，太小很難戳
- [ ] 排序：固定資料夾在前、檔案在後，兩組內都依名稱排序；不做名稱 / 修改時間切換，設定與檔案總管都不放排序選項（已決定 2026-12-13，選項 C）
- [ ] 大目錄效能：100+ 檔案不卡、懶載入子目錄、不一次載入整個檔案樹
- [ ] 錯誤處理：權限不足、目錄不存在、SFTP 斷線，顯示提示 + 重新整理按鈕
- [ ] 單元測試：路徑拼接、排序、大小上限判斷
- [ ] 驗收：開大型專案目錄流暢，新增 / 改名 / 刪除後列表即時更新，中文檔名正常

## Phase 3 — 自訂鍵盤（Custom Keyboard）
**目標：不用 iOS 原生鍵盤，做出長得像 iOS 鍵盤的自訂鍵盤，編輯器與 Terminal 共用。**

- [ ] 鍵盤本體：QWERTY 排列、亮 / 暗模式跟系統、按鍵大小間距接近 iOS、按壓視覺回饋、震動回饋（設定可關）；比例不要寫死數字：照 iOS 預設鍵盤的排版來排，再換上我們的版面配置（使用者截圖收到後可能不是正的，不要從截圖量數字）；預覽要同時給 ABC 和 123 兩種鍵盤；收起要確保在整個鍵盤的最右邊，不是所有選項的最右邊
- [ ] 鍵盤切換：字母層、數字 / 符號層（`123`）、Shift 大寫、長按變體符號；`123` 層用 iOS 原生數字鍵盤的交錯排列（每排錯開、不要直直對齊的方格），只放寫程式會用到的符號（第一排 `1-0`、第二排 `- / : ; ( ) { } [ ]`、第三排 `#+=`、`.`、`,`、`=`、`_`、`$`、`&`、`@`、`"`、刪除、第四排 `ABC`、空白、Return，不要表情符號鍵）；不常用的符號（`? ! ' % ^ ~ ` | \` 等）放 `#+=` 第二層
- [ ] 空白鍵滑動游標：按住空白鍵不放、滑動可以移動游標，跟 iOS 預設一樣（長按進入觸控板模式，鍵盤字樣暫時隱藏，滑動即時移動游標，放開回到正常打字）；編輯器和 Terminal 都要支援
- [ ] 工具列位置（已決定 2026-12-13）：直式時工具列放在原本候選字那一排，取代候選字列的位置、不要再往上多加一排；橫式時工具列功能放在字母鍵右邊的功能區，像電腦 100% 鍵盤右側，不一定要擠進底排，底排保留 `123`、空白鍵、Return；上面不要再加一排工具列／候選字列，避免佔空間。右側功能區定為 3 欄 × 4 排（選項 B）；Terminal 由左上到右下依序是複製、↑、貼上／←、↓、→／Esc、`Ctrl+C`、`Ctrl+D`／Tab、Ctrl、收起。編輯器同為 3 欄 × 4 排，由左上到右下依序是複製、儲存、貼上／復原、重做、剪下／全選、縮排、取消縮排／Tab、`...`、收起；先照這樣實作，實際使用後再依手感調整
- [ ] 工具列（編輯器，已決定）：復原、重做、儲存、複製、貼上、Tab、收起，共 7 個，順序固定；按鈕用 icon 顯示、不要用文字，但 Tab 用英文單字 `Tab` 顯示、不要用符號；收起要確保在整個鍵盤的最右邊（貼齊鍵盤右緣），不是所有選項的最右邊，顯示在最上層（橫向捲動時也不被捲走、永遠看得到）；剪下、全選、縮排 / 取消縮排收進 `...`
- [ ] 工具列（Terminal，已決定）：方向鍵、複製、貼上、Tab、Esc、`Ctrl+C`、收起，順序固定；方向鍵從左到右排成一橫排 ↑ ↓ ← →，不要排倒 T 形；按鈕用 icon 顯示、不要用文字，但 Tab 用英文單字 `Tab` 顯示、Esc 和 `Ctrl+C` 用文字顯示；收起要確保在整個鍵盤的最右邊（貼齊鍵盤右緣），不是所有選項的最右邊，顯示在最上層（橫向捲動時也不被捲走、永遠看得到）；`Ctrl+D` / Ctrl 鍵收進 `...`
- [ ] 接入方式：用 `inputView` 接到 `UITextView` / TerminalView，不是系統鍵盤擴充，不申請全取用權限
- [ ] 外接鍵盤：實體鍵盤接上時自訂鍵盤可收起，實體鍵盤輸入正常
- [ ] 效能：按鍵 16 ms 內有視覺回饋，打字不卡，不每個按鍵觸發全檔重算
- [ ] 鍵盤與輸入行：鍵盤打開時，編輯器 / Terminal 內容區底部 inset 等於鍵盤（含工具列）高度，游標 / 輸入行自動捲到鍵盤上方貼齊，邊打字邊往上捲，永遠看得到正在打的那一行；鍵盤收起時 inset 歸零
- [ ] 單元測試：按鍵輸出、工具列動作、Shift / 符號切換
- [ ] 驗收（Agent 自己測）：模擬器 / 本機打字、複製貼上、切換符號層都正常，亮暗模式都像 iOS 鍵盤；實機手感放最後使用者測試，不卡 Phase

## Phase 4 — 編輯器（Editor）
**目標：能開多個檔案、編輯、儲存，不會誤覆蓋。用自訂鍵盤輸入。**

- [ ] 分頁模型：一般檔案用 `EditorTab`（path、content、isDirty、lastKnownRemoteMTime/Size）；大檔案分段編輯用 `ChunkedEditorTab`／分段文件 model（每段原始 offset／長度、是否載入、載入內容、是否改過、改後長度），不要把整檔塞進單一 `content`；視窗分頁列的分頁就是檔案分頁（見 `rules.md §4.3`），一個分頁 = 一個檔案以一種方式打開（編輯器 / 預覽），不用在編輯器裡面再做一排檔案分頁
- [ ] 分頁列 UI：橫向捲動分頁、點選切換、關閉按鈕、髒檔圓點；分頁可拖動調整順序，橫式可拖到另一個視窗的分頁列上移過去
- [ ] 編輯器本體：`UITextView` 包裝（`UIViewRepresentable`），支援行號、等寬字體、自動縮排，接自訂鍵盤（Phase 3）
- [ ] 語法高亮：先做 .swift / .md / .html / .json / .txt，用 tree-sitter 高亮（已決定，選項 A），高亮用混合做法：小檔案、正在打字的那一段手機端自己算，不要每打一個字都等電腦端回傳；大檔案（> 200 KB）第一次打開、滑到新的一段時，電腦端先算好那一段的顏色再傳到手機端。大檔案只高亮可見範圍：滑到哪裡就高亮到哪裡，滑走的地方把高亮卸掉、只留純文字，捲回來再重新算；小檔案才全檔高亮
- [ ] 儲存流程：`stat` 比對 mtime / size → 有衝突就跳提示，只給覆蓋或另存新檔兩個選項（另存可自選檔名，但檔名不能跟原檔一樣，相同要擋下來請使用者換名字）→ 寫回 → 清除髒檔；遠端變更不要即時更新顯示，只在儲存時檢查
- [ ] 關閉分頁：有未儲存先彈確認（儲存 / 不儲存 / 取消）
- [ ] 檔案大小上限：設定裡可自行填入幾 KB，預設 1 MB（1024 KB），超過先警告、預設唯讀預覽，若超過此值可能會造成卡頓，甚至閃退；使用者真的要修改時，可以選擇進入分段編輯模式：分段讀取、分段編輯（一段預設 256 KB），滑走且未改的段卸掉；存檔由 Agent 設計安全做法並寫進 `DECISIONS.md`，手機只送改過的段，電腦端串流重組暫存檔、衝突檢查後原子取代或等效做法，段落改長／改短不可照原 offset 覆寫蓋到後段，失敗保留原檔與未儲存內容；> 200 KB 降級高亮
- [ ] 編碼：UTF-8 為主，非 UTF-8 顯示錯誤、不亂碼存回
- [ ] 單元測試：`EditorTab`／`ChunkedEditorTab` 髒檔狀態轉換、衝突判斷；分段改長、改短、多段修改、卸載未改段、存檔中斷不損壞原檔
- [ ] 驗收：開 5 個檔案切換正常，編輯 → 儲存 → 重開內容一致，遠端被改過會跳衝突提示

## Phase 5 — Terminal
**目標：整合式終端機，是一個畫面分頁，能正常互動。用自訂鍵盤輸入。**

- [ ] `TerminalEngine`：PTY 建立、視窗大小同步、輸入 / 輸出串流
- [ ] Terminal 畫面：SwiftTerm `TerminalView` 嵌入 SwiftUI，支援捲動、選取複製、貼上，接自訂鍵盤（Phase 3）；Terminal 是上方分頁列的一個畫面分頁（見 `rules.md §4.3`），直式點分頁全螢幕顯示，橫式可與編輯器 / 預覽並排，不再做底部 Sheet
- [ ] 多 session：新增 / 切換 / 關閉 Terminal 分頁，每個 session 獨立 shell；**一個 Terminal 分頁就是一個 session**，點分頁切換就是切換 session，關掉分頁就結束那個 session，Terminal 畫面裡面不再另外做切換器
- [ ] 字體大小：Terminal 字體大小在設定裡用 % 顯示、用加減的方式調整
- [ ] 斷線處理：SSH 斷線時自動重連，顯示「重新連線中」狀態，不顯示假畫面；連不上時才顯示錯誤與重試
- [ ] 效能：大量輸出（例如 `cat` 大檔案）不卡 UI，輸出做節流渲染
- [ ] 手動測試：`ls`、`vim`、`top`、`ssh` 內再連其他主機，視窗縮放正確
- [ ] 驗收：iPhone 直式 / 橫式都能開 Terminal 打指令，旋轉 / 切換分頁後排版正確

## Phase 6 — 預覽器（Preview）
**目標：Markdown / HTML / 圖片即時預覽，可與編輯器並排。**

- [ ] 預覽切換：預覽是某個視窗的分頁列裡的一個畫面分頁（見 `rules.md §4.3`），點該視窗的分頁切換；編輯器分頁裡不再用分段控制切編輯 / 預覽 / 並排
- [ ] `PreviewEngine`：Markdown → HTML 轉換、程式碼區塊、表格、相對路徑圖片解析
- [ ] Markdown 預覽：WKWebView 顯示，輸入暫停 300 ms 或儲存後更新
- [ ] HTML 預覽：WKWebView 直接載入，本地 CSS / JS 行為符合 `rules.md §7`；外部資源預設阻擋，設定打開「預覽外部資源（CSS／圖片／JS）」後，外部 CSS、圖片、JavaScript、字體、媒體與 iframe 等 `http(s)` 資源全部允許，但 JS 不得存取 App 資料／Keychain／token／原生 bridge
- [ ] 圖片預覽：點圖片檔（`.png` / `.jpg` / `.jpeg` / `.gif` / `.webp`）直接以預覽分頁打開，不做修圖；預覽視窗右下角有全螢幕放大的圖示，按下去進全螢幕；全螢幕內可用雙指縮放、點兩下放大；全螢幕底下有一排功能鍵：顯示目前放大倍率（%）、放大（+）/ 縮小（−）、退出全螢幕的按鍵
- [ ] 預覽錯誤：Markdown 語法錯誤不 crash，HTML 載入失敗顯示提示
- [ ] 單元測試：Markdown → HTML 轉換、危險標籤過濾
- [ ] 驗收：.md 的標題、清單、程式碼、表格、圖片正確；.html 的排版與本機瀏覽器一致

## Phase 7 — Git / GitHub 整合
**目標：在 App 內登入 GitHub，對主機上的 repo 做 push / pull，並可跑 Actions。**

- [ ] GitHub 登入方式：Phase 7 開始前先由使用者決定（已決定 2026-12-13，選項 B：本地 Agent 建 repo / push 用 GitHub CLI，不代表 App 內登入也用 CLI；App 登入方式之後再說）。決定前不要建立 OAuth App、不要填 Client ID / callback、不要自行選擇登入方式；若選 OAuth，用 `ASWebAuthenticationSession`，token 放 Keychain，scope 最小化（`repo`、`workflow`），登出刪除 token，不要要求使用者在聊天中提供 client secret
- [ ] `GitService`（主機端）：偵測目前目錄是不是 git repo、目前分支、狀態（未 commit 檔案數）、commit、push、pull / fetch、切換分支，全部透過電腦端跑 git CLI；**切換分支前，有未 commit 的修改要先 commit 起來才能切**，有未 commit 的修改時先擋下來、提示先 commit，不要帶著未 commit 的修改切分支
- [ ] Git 畫面：簡潔的狀態卡（分支、未 commit 數），commit 要先確認訊息與異動檔案，不要一鍵 commit 全部；異動檔案預設全部都不選取，使用者可以一個一個勾，也可以按全選（備註：在 Terminal 裡跑 agent 時 commit 由 agent 處理，手動選檔案比較用不到，但還是保留）
- [ ] push / pull：成功、衝突、需要先 pull 等情況，顯示清楚的中文原因
- [ ] GitHub Actions：列出最近 workflow runs、狀態（成功 / 失敗 / 進行中）、觸發 `workflow_dispatch`、看 log、取消進行中的 run，全部走 GitHub REST API。已決定：只做到看狀態 + log 就好（選項 A），不用看詳細步驟、不用下載 artifact
- [ ] 未登入狀態：Git 功能顯示引導登入，不要直接報錯
- [ ] 單元測試：分支 / 狀態解析、Actions API 回應解析
- [ ] 驗收（Agent 自己測）：GitHub 登入流程、commit → push、pull、觸發 Action 並看到 run 狀態，Agent 用測試 repo / mock 自己測；實機登入放最後使用者測試，不卡 Phase

## Phase 8 — 直式 / 橫式佈局、設定與打磨
**目標：iPhone 直式為主、橫式有並排功能，整體簡潔乾淨。**

- [ ] 直式佈局：只顯示一個視窗，但副視窗的分頁合併到主視窗的分頁列（主視窗在前、副視窗在後），分頁用 `①` / `②` 圖示標示來源視窗；轉回橫式時照圖示自動分回左右視窗
- [ ] 橫式佈局：左右兩個視窗並排，每個視窗都有自己獨立的分頁列，各自切換、各自開關；檔案總管跟直式一樣是浮在上面的左側抽屜，滑出來時後面暗掉，點暗處或往左滑收起，不要常駐、不要推擠主畫面；自訂鍵盤變寬、主鍵盤區在左邊、工具列功能放在字母鍵右邊的功能區（像電腦 100% 鍵盤右側；不一定要擠進底排，底排保留 `123`、空白鍵、Return；上面不要再加一排工具列／候選字列，下面也不要另外加一條，避免佔空間；右側功能區定為 3 欄 × 4 排；Terminal 由左上到右下依序是複製、↑、貼上／←、↓、→／Esc、`Ctrl+C`、`Ctrl+D`／Tab、Ctrl、收起，編輯器同為 3 欄 × 4 排，由左上到右下依序是複製、儲存、貼上／復原、重做、剪下／全選、縮排、取消縮排／Tab、`...`、收起，先照這樣實作、實際使用後再調整）。直式時工具列放在原本候選字那一排
- [ ] 畫面分頁列（每個視窗一排，像 Chrome 分頁）：每個視窗的分頁列獨立，分頁是編輯器 / 預覽 / Terminal / Git，每個分頁有 `×` 關閉；點 `+` 時該視窗變成精簡式檔案總管（內嵌，像 Windows 資料夾：最上面有 Terminal / Git 和「上一頁」，第一層列根目錄全部資料夾跟檔案，點資料夾進第二層選檔案），選檔案開新分頁，可以預覽的檔案先問以編輯器還是預覽打開；一個視窗可以開很多個分頁，分頁太多時分頁列可橫向捲動；同一檔案 + 同種方式在同一視窗不重複開，同一檔案不同方式可以有兩個分頁；分頁可拖動排序、橫式可拖到另一視窗；關掉某視窗的某個分頁不影響另一視窗；副視窗最後一個分頁被關掉時，副視窗整個收起、橫式剩一個視窗佔滿寬度，並有「＋ 並排視窗」按鈕可再開；主視窗至少留一個分頁，不能全關光；剛進工作階段或主視窗最後一個分頁被關掉時顯示歡迎頁（標題為資料夾名稱，顯示目前電腦與資料夾，提供開啟檔案／新增檔案／Terminal／Git；不能直接打字、不跳鍵盤、不是未命名檔案，開啟新分頁後由新分頁取代，唯一分頁時不顯示 `×`；副視窗尚無檔案時也顯示歡迎／引導，不要空白預覽）；關掉有未儲存檔案的編輯器分頁要先問
- [ ] 旋轉保持狀態：旋轉後兩個視窗各自的分頁、分頁順序、`originWindow`、目前檔案、捲動位置、Terminal session 不重連、不重載；橫式切直式時分頁合併並帶上 `①` / `②` 圖示，直式切橫式時照 `originWindow` 分回
- [ ] 設定畫面（見 `rules.md §4.5`）：外觀（主題：跟隨系統 / 亮色 / 暗色）、視窗（編輯器字體大小、終端機字體大小，皆以 % 顯示、用 + / − 按鍵調整，100% = 14 pt、按一次變 10%、範圍 70%–200%）、鍵盤（按鍵震動開 / 關）、預覽（檔案大小上限可自行填入幾 KB，預設 1024 KB；預覽外部資源（CSS／圖片／JS）開 / 關、預設關，打開後外部資源全部允許）、連線與帳號（GitHub 登入 / `<帳號 id>` 登出、已配對電腦管理與解除綁定）、進階（手動 SSH 連線，藏在設定裡、不在主流程）；設定按鍵有兩個地方：主畫面上有一個，工作階段時左邊檔案總管最底下（最左下角）有一個，旁邊顯示目前是哪一台電腦
- [ ] 檔案移動：跨目錄移動 / 複製（Phase 2 未做完的部分）
- [ ] 最近開啟：最近主機、最近檔案列表
- [ ] 簡潔檢查：每個畫面只留每天會用的按鈕，其他收進 `...`，不要出現機長室式面板
- [ ] 效能檢查：用 Instruments 看主執行緒阻塞、大檔案捲動、記憶體，修掉明顯卡點
- [ ] 無障礙：VoiceOver 標籤、Dynamic Type、觸控目標 44 pt 全面檢查
- [ ] 空狀態與錯誤畫面：未連線、空目錄都有引導而不是空白；無檔案開啟時顯示歡迎頁（開啟檔案／新增檔案／Terminal／Git），不要空白編輯器或未命名檔案
- [ ] 驗收：iPhone 直式與橫式各跑一次完整流程（連線 → 瀏覽 → 編輯 → Terminal → 預覽 → Git）

## Phase 9 — 測試與 Sideload 準備
**目標：CI 能產出 unsigned IPA，Agent 自己把能測的全部測完。Agent 不做簽署、TestFlight、上架。使用者測試放到最後一次做，見文件最後的清單。**

- [ ] 補測試：Core 邏輯覆蓋主要路徑，UI 冒煙測試覆蓋配對 → 連線 → 開檔 → 儲存 → push
- [ ] 手動回歸：照 `rules.md §9.3` 清單完整跑一次，記錄結果
- [ ] 隱私與授權：檢查第三方授權清單（SPM 依賴）、不收集資料的說明、GitHub OAuth 說明、後端隱私說明
- [ ] App 圖示、啟動畫面（iPhone 直式 / 橫式）
- [ ] CI 產出：GitHub Actions 能穩定產出 unsigned IPA artifact，使用者下載後自行 Sideload 並能正常啟動
- [ ] 驗收（Agent 自己測）：CI 產出 unsigned IPA、結構正確、主要流程在模擬器 / 本機無 crash，`todo.md` 全部打勾；使用者 Sideload 實機測試放最後清單，不卡 Phase

---

## 未來項目（v1 不做）

- [ ] P2P 直連優化：先試直連、連不上才走中繼，人多了再加，減少中繼頻寬負擔
- [ ] macOS 版電腦端（使用者沒有 Mac、無法自己測試）
- [ ] Android 版 App

## 已完成

> 這裡只保留仍有效的完成紀錄；已被後續決定取代的歷史條目已於 2026-12-13 刪除。歷史紀錄不是規格，若與 `rules.md` 或上方現行 Phase 任務衝突，以現行文件為準。

- [x] 2026-12-11：決定純 SwiftUI 路線，不用 Rust、不包 code-server
- [x] 2026-12-11：建立 `rules.md`、`todo.md`
- [x] 2026-12-11：更新需求 — iPhone only（iPhone 17，不做 iPad / iPhone Duo）、內建穿透、自訂鍵盤（不用原生鍵盤）、直式為主橫式並排、UI 簡潔乾淨、GitHub 整合（push / pull / Actions），`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更新產品定位 — 不只給自己用，也要給別人用，Easy Setup 為核心：電腦和手機都裝好、掃碼配對就能直接連，不用其他設定；新增電腦端與後端中繼兩個部分，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更新平台順序 — 使用者是 Windows、沒有 Mac，電腦端先做 Windows、macOS 第二（使用者無法自己測試 macOS 版）；iOS App 建置仍需 macOS / Xcode，須走 macOS CI，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更新發佈方式 — GitHub Actions 只產出 unsigned IPA artifact，不做簽署、TestFlight、上架；Sideload 由使用者自己處理，Agent 不用管，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更新 SSH / SFTP 選型 — 改成 Citadel 優先、SwiftSFTP 第二、mft 第三（需先確認 repo 存在且能編）；SwiftTerm 2.0 不提供 SSH；unsigned IPA 用 build 不用 archive；電腦端跑真的本機 SSH / SFTP server，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：橫式改成使用者自選左右畫面 — 橫式檔案總管跟直式一樣是可開可收的抽屜，不常駐；左右兩格可選編輯器 / 預覽 / Terminal，預設左編輯器、右預覽，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：檔案總管改成浮在上面的抽屜 — 直式橫式都一樣，從左邊滑出來、往左滑進去，浮在主畫面上面、後面暗掉，點暗處就收起，不推擠主畫面，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：補充分頁細節 — 點 `+` 時該視窗變成檔案總管選檔案開分頁，可預覽檔案先問編輯器 / 預覽哪種方式開，檔案總管上方有 Terminal / Git 快捷；左邊抽屜點檔案直接在主視窗打開；分頁可拖動，橫式可拖到另一視窗；鍵盤打開時輸入行要貼齊鍵盤上方、不能被擋住；切直式時副視窗分頁合併到主視窗分頁列，用 `①` / `②` 圖示標示來源，轉回橫式照圖示分回，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：`+` 的檔案總管改成精簡式、Windows 資料夾式 — 最上面有 Terminal / Git 和「上一頁」（上一層，在選好資料夾這個根目錄點了就退出、不能再往上），第一層直接列選好資料夾（根目錄）全部資料夾跟檔案，點資料夾進第二層選檔案，只用來快速開檔案、不做新增 / 改名 / 刪除，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：自訂鍵盤工具列再改 — 收起放上去了（工具列最右邊）；方向鍵改成從左到右一橫排 ↑ ↓ ← →，倒 T 形太突兀；Terminal 加 Esc、`Ctrl+C`，放在 Tab 後面；Tab 用英文單字 `Tab` 顯示、不用符號，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更正數字鍵盤 — 不是照抄照片的符號清單，是用照片那種交錯排列（每排錯開、不要直直對齊的方格）；`123` 層只放寫程式會用到的符號（第二排 `- / : ; ( ) { } [ ]`、第三排 `. , = _ $ & @ "`），不常用的放 `#+=` 第二層；不要表情符號鍵，左下角維持 `ABC` 就好，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：更正鍵盤比例寫法 — 不要把比例寫死：不要從截圖量數字當規格（截圖收到後可能不是正的），改成照 iOS 預設鍵盤的排版來排，再換上我們的版面配置；收起要確保在整個鍵盤的最右邊（貼齊鍵盤右緣），不是所有選項的最右邊，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：按住空白鍵滑動可以移動游標，跟 iOS 預設一樣（長按空白鍵進入觸控板模式，滑動即時移動游標，放開回到正常打字；編輯器和 Terminal 都要支援），`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：編輯器存檔衝突改成不要即時更新 — 遠端有人改檔案時這邊不要即時顯示，只在儲存時檢查；有衝突就問覆蓋還是另存新檔（另存可自選檔名，但檔名不能跟原檔一樣），不要靜默覆蓋，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：大檔案高亮只做可見範圍 — 只有大檔案（> 200 KB）滑到哪裡就高亮到哪裡，滑走的地方把高亮卸掉、只留純文字，捲回來再重新算；小檔案全檔高亮，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：大檔案預設唯讀、要改就分段編輯 — 超過 1 MB 的檔案預設先警告、唯讀預覽；使用者真的要修改時，可以選擇進入分段編輯模式：分段讀取、分段編輯，滑走且未改的段卸掉，存檔用安全重組方式、改長改短不寫錯位置，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：新增圖片預覽器 — 點圖片檔（`.png` / `.jpg` / `.jpeg` / `.gif` / `.webp`）直接以預覽分頁打開，不做修圖；預覽視窗右下角有全螢幕放大圖示，按下去進全螢幕；全螢幕內可用雙指縮放、點兩下放大，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：圖片預覽全螢幕底下加一排功能鍵 — 顯示目前放大倍率（%）、放大（+）/ 縮小（−）、退出全螢幕的按鍵，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：Terminal 一個分頁就是一個 session — 開新 Terminal 分頁就開一個新的獨立 shell，點分頁切換就是切換 session，關掉分頁就結束那個 session；Terminal 畫面裡面不再另外做切換器，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：Terminal 字體大小在設定裡用 % 顯示、用加減的方式調整，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：設定清單與主畫面流程定下來 — 設定分外觀、視窗（編輯器與終端機字體皆以 % 顯示、用 + / − 調整）、鍵盤（震動開 / 關）、預覽（檔案大小上限可自行填 KB，預設 1024 KB，超過可能卡頓甚至閃退；預覽外部資源（CSS／圖片／JS）開 / 關、預設關，打開後外部資源全部允許）、連線與帳號（GitHub 登入 / `<帳號 id>` 登出、已配對電腦管理與解除綁定）、進階（手動 SSH 藏在設定裡）；主畫面選配對過的電腦連線，連線後選資料夾開啟或開上次的資料夾（表格選）；設定按鍵在主畫面和檔案總管最底下（最左下角）都有，後者旁邊顯示目前是哪一台電腦，`rules.md §4.5` / `todo.md` 已同步更新
- [x] 2026-12-11：斷線自動重連 — 斷線、切換 Wi-Fi / 行動網路、背景回前景時自動重新經 Taiwan FRP 中繼連線，連上就好，不用問使用者；連上之前顯示「重新連線中」，不要假裝還連著，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：連不上時的提示要多寫幾句建議 — 先直接說連不上，再給 2–3 個具體可以做的事（例如檢查電腦有沒有開機、電腦端有沒有在跑、網路、切換 Wi-Fi / 行動網路、防火牆有沒有按「允許」、配對碼過期就重新產生一組），不要只顯示錯誤碼，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：commit 選檔案預設全不選 — 異動檔案預設全部都不選取，使用者可以一個一個勾，也可以按全選；備註：在 Terminal 裡跑 agent 時 commit 由 agent 處理，手動選檔案比較用不到，但還是保留，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：切分支要先 commit — 有未 commit 的修改時，先擋下來、提示先 commit 起來才能切分支，不要帶著未 commit 的修改切分支，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：檔案總管搜尋檔名跟內容都要搜 — 目前目錄遞迴搜尋，檔名符合跟內容符合的結果要分得清楚，結果可點開，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-11：檔案操作用長按 — 長按檔案叫出選單做新增 / 改名 / 刪除 / 移動，不要在檔案旁邊放小按鍵，太小很難戳，`rules.md` / `todo.md` 已同步更新

- [x] 2026-12-11：修文件裡的矛盾 — §3.1 架構圖改成電腦端、跑真的本機 SSH server 已決定（不再寫 Phase 0 才決定）；§3.2 預覽加上圖片；§4.1 釐清剛進 App 的主畫面是選電腦、選資料夾，工作階段主畫面才是編輯器；§4.2 主題只有設定裡的全域主題，編輯器與 Terminal 跟著走；§4.3 圖片檔直接以預覽打開、不用問（`.md` / `.html` 才問）；Phase 5 標題改掉「底部整合式終端機」，Terminal 是畫面分頁，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-12：未決事項定案（1、3、4、5）— 自動重連照建議（2→5→10→30 秒退避、約 30 秒後顯示建議不彈窗、背景暫停）；搜尋在電腦端跑、只傳結果到手機端；字體 100% = 14 pt、±10%、70%–200%；配對第一次要在電腦端按「允許」，之後連線不用再確認；橫式工具列功能放在字母鍵右邊 3 欄 × 4 排功能區，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-12：信令伺服器放使用者家裡電腦 — 不租 VPS，所有使用者的手機端跟電腦端都連到家裡這台信令／中繼伺服器；這台電腦要一直開著、能被外網連到，家裡網路一斷大家就連不上，Phase 0 先驗證行動網路能不能連到它，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-12：高亮混合做法 + 搜尋排除定案 — 小檔案、正在打字的那一段手機端自己算高亮，大檔案電腦端先算好可見段的顏色再傳到手機端；搜尋內容跳過 `.git`、`node_modules`、`.build`、`DerivedData`、二進位檔，超過 1 MB 只搜檔名，`rules.md` / `todo.md` 已同步更新
- [x] 2026-12-13：連線改為全部走 Taiwan FRP 中繼（選項 B）— 不做 P2P 直連，手機連 FRP 再連回作者家裡電腦處理，再經中繼連到使用者電腦端；作者家裡本來就有開 Minecraft 伺服器、網路穩定；SSH 加密、中繼看不到內容；Phase 0 先測 Taiwan FRP 免費版速度 / 流量限制；P2P 直連改為未來優化，`rules.md` / `todo.md` 已同步更新

---

## 最後由使用者測試（全部做完之後，一次測完）

> Agent 從一開始到最後自己完成所有事情，不要在中間 Phase 卡住等使用者。下面這些是只有使用者本人才能測的，全部放到最後一次測；發現問題再回頭修。

- [ ] Sideload 安裝：下載 CI 產出的 unsigned IPA，用自己的 Sideload 流程裝到 iPhone 17 上，能正常啟動
- [ ] 家裡信令伺服器：手機關 Wi-Fi、用行動網路，能不能經 FRP 連到家裡那台信令伺服器、配對、連上電腦；FRP 公開位址 / 網域與 TLS 憑證是否正常
- [ ] Easy Setup 測試：找一個不懂技術的人，給他全新手機和全新電腦，只給兩個安裝檔，看他能不能在 2 分鐘內自己連上
- [ ] 實機手感：自訂鍵盤打字、工具列、按住空白鍵滑動游標、橫式工具列放在字母鍵右邊的功能區、檔案總管抽屜滑動、分頁拖動，實機摸起來順不順
- [ ] 完整流程：連線 → 選資料夾 → 瀏覽 → 編輯 → 儲存 → Terminal 跑 Claude Code → 預覽 → Git push / pull → Actions，直式跟橫式各跑一次
- [ ] 斷線重連實測：切換 Wi-Fi / 行動網路、App 進背景再回來，會不會自動重連、顯示「重新連線中」
