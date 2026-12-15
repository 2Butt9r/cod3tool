<div align="center">
  <h1>Cod3Tool</h1>
  <p>在 iPhone 上遠端編輯電腦檔案、跑 Terminal 的觸控優先工具</p>
</div>

<br><br>

## ✨ 功能特色

- 像 VS Code 一樣的檔案總管：打開、編輯電腦上的檔案
- 內建 Terminal，可以直接在手機上跑指令
- Markdown / HTML / 圖片預覽器
- 為觸控設計的自訂鍵盤，含程式常用符號與工具列
- Git / GitHub 整合：登入後可 push、pull、看 Actions
- Easy Setup：手機掃 QR Code 或輸入 6 位配對碼即可連線，不用設定 IP、不用開 port、不用 VPN

> ⚠️ 注意：Cod3Tool 還在開發中，尚未正式發布。目前功能仍在逐項完成與驗證，介面與流程都可能再調整。

<br><br>

## 🚀 快速開始

1. 在 Windows 電腦安裝並開啟 Cod3Tool 電腦端
2. 在 iPhone 開啟 Cod3Tool，掃描電腦端顯示的 QR Code（或輸入 6 位配對碼）
3. 在電腦上按下「允許」完成第一次配對
4. 選擇要開啟的資料夾，開始編輯

之後連線只要點一下已配對的電腦，不用再按確認。

<br><br>

## 🪟 電腦端安裝（Windows）

1. **SmartScreen**：雙擊 `Cod3ToolAgent.exe` 後若出現「Windows 已保護您的電腦」，點「**更多資訊**」→「**仍要執行**」。
2. **防火牆**：第一次啟動彈出防火牆提示時，勾選「私人網路」並按「**允許存取**」。

電腦端只主動向外連線、不需要手動設定路由器或 port 轉發。

<br><br>

## 📱 系統需求

<table>
  <thead>
    <tr>
      <th></th>
      <th>需求</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>手機端</td>
      <td>iPhone（iOS 17+）</td>
    </tr>
    <tr>
      <td>電腦端</td>
      <td>Windows（macOS 支援規劃中）</td>
    </tr>
  </tbody>
</table>

<br><br>

## 🔒 連線安全

手機與電腦之間的檔案與 Terminal 流量都經過 SSH 加密，中繼伺服器只看得到密文，看不到你的檔案內容、密碼或金鑰。

<br><br>

## ⚠️ 免責聲明

本專案仍在開發階段，僅供學習與研究使用。請只連線到你自己信任的電腦，開發者不對任何使用後果負責。
