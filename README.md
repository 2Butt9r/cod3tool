# Cod3Tool

在 iPhone 上，裝好「手機端」和「電腦端」、掃碼配對後就能直接連到自己的電腦：瀏覽與編輯遠端檔案、使用整合式 Terminal、Git / GitHub 整合，並附 Markdown / HTML / 圖片預覽。

純 SwiftUI（iOS 17+，iPhone only），Easy Setup 為核心：電腦和手機都裝好、掃碼配對就能連，不用其他設定。

## 產品組成（三個部分，缺一不可）

| 部分 | 目錄 | 說明 |
|---|---|---|
| 手機端（iPhone App） | `Cod3Tool/` | 純 SwiftUI，本文主要規範對象。iOS 17+、iPhone only。 |
| 電腦端（Desktop Agent） | `Cod3ToolAgent/` | Windows 系統匣常駐程式（v1），C# / .NET。內含本機 SSH / SFTP server（只綁 localhost）。 |
| 後端（信令 + 中繼） | `Cod3ToolSignaling/` | Go。部署在作者家裡的電腦上（不租 VPS），外網經 Taiwan FRP 穿透。 |

```
iPhone App (手機端, SwiftUI)
  │  WSS / HTTPS 經 Taiwan FRP（配對、狀態、信令 + 中繼轉發加密後的 SSH 資料）
  ▼
作者家裡電腦：信令 + 中繼伺服器
  ▲  電腦端主動連出到中繼（不用開 port）
  │
使用者電腦端 (Windows 系統匣常駐程式, v1)
  │  本機提供檔案 / Terminal / Git 服務（本機 SSH / SFTP server）
  ▼
使用者電腦的檔案系統
```

v1 全部走 Taiwan FRP 中繼，不做 P2P 直連。SSH 在通道內加密，中繼只轉發加密後的資料、看不到明文。

## 各部分建置

### 手機端（iOS）
iOS 只能用 macOS + Xcode 編譯。本專案用 **XcodeGen** 在 CI 產生 `.xcodeproj`（`Cod3Tool/project.yml` 是來源），所以：

- **本機（Windows）**：寫程式碼、跑 Core 邏輯測試（需 macOS 才能編 iOS）。
- **CI（GitHub Actions macOS runner）**：`xcodegen generate` → `xcodebuild build-for-testing -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` → 打包成 **unsigned IPA** artifact。
- 使用者下載 unsigned IPA 後自行 Sideload；CI 不做簽署、不上 TestFlight、不上架。

### 電腦端（Windows，C# / .NET 10）
```
cd Cod3ToolAgent
dotnet build
dotnet run
```

### 後端（信令 + 中繼，Go）
```
cd Cod3ToolSignaling
go build ./...
go run ./cmd/signaling
```

## 本機測試環境需求
- **Windows 優先**：電腦端（.NET 10）與本機 SSH / SFTP server 在 Windows 本機建置、執行、測試。
- **iOS 建置需 macOS CI**：Windows 本機無法編 iOS App，靠 GitHub Actions macOS runner 產 unsigned IPA。
- **後端**：Go 工具鏈；本機可起信令 + 中繼並用測試 client 驗證 WSS / 配對 / Proxy Protocol v2。
- **Taiwan FRP**：外網穿透由 Taiwan FRP 提供（frps 在 Taiwan FRP 端），家裡電腦主動連出。本 repo 不含真實密碼、金鑰與位址。

## 文件
- `rules.md`：工作守則（改動需經使用者同意）。
- `todo.md`：任務清單，唯一進度來源。
- `DECISIONS.md`：架構與選型決策紀錄。
