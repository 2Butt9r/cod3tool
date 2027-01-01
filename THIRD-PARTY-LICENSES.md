# 第三方授權清單

Cod3Tool 使用下列第三方開源元件。各元件的完整授權條款以其原始專案為準；
本清單於 2027-01-01 依實際依賴（`Cod3Tool/Package.swift`、
`Cod3Tool/project.yml`、電腦端 `.csproj`、`Cod3ToolSignaling/go.mod`）核對。

## iPhone App（Swift Package Manager）

| 元件 | 用途 | 授權 |
| --- | --- | --- |
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | SSH 協定 | Apache-2.0 |
| [swift-nio](https://github.com/apple/swift-nio) | 非同步網路框架 | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto) | Ed25519 裝置金鑰 | Apache-2.0 |
| [SwiftTreeSitter](https://github.com/ChimeHQ/SwiftTreeSitter) | 語法高亮綁定 | BSD-3-Clause |
| [tree-sitter](https://github.com/tree-sitter/tree-sitter) | 語法解析引擎 | MIT |
| [tree-sitter-swift](https://github.com/alex-pinkus/tree-sitter-swift) | Swift 語法 | MIT |
| [tree-sitter-json](https://github.com/tree-sitter/tree-sitter-json) | JSON 語法 | MIT |
| [tree-sitter-html](https://github.com/tree-sitter/tree-sitter-html) | HTML 語法 | MIT |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | Terminal 模擬器 | MIT |

間接依賴（由上述元件引入）：swift-atomics、swift-collections、
swift-system、swift-asn1，皆為 Apache-2.0。

## 電腦端（Windows，.NET）

| 元件 | 用途 | 授權 |
| --- | --- | --- |
| [ApacheMinaSSHD.NET.Wrapper](https://github.com/PortaSFTPServer/ApacheMinaSSHD.NET)（Apache MINA SSHD） | 本機 SSH／SFTP server | Apache-2.0；其中 IKVM 包裝層為 LGPL-2.1，僅影響該層，不影響 Cod3Tool 本體 |
| [QRCoder](https://github.com/codebude/QRCoder) | 配對 QR 碼產生 | MIT |

## 信令／中繼伺服器（Go）

| 元件 | 用途 | 授權 |
| --- | --- | --- |
| [gorilla/websocket](https://github.com/gorilla/websocket) | WebSocket 連線 | BSD-2-Clause |

全部依賴為 MIT／Apache-2.0／BSD／LGPL-2.1（僅 IKVM 層），無 GPL 元件。
