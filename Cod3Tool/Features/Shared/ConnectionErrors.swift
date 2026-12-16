// ConnectionErrors.swift
// 連線錯誤處理：把各種連不上的原因（電腦離線、配對碼錯誤或過期、中繼連不上、
// 網路失敗）翻譯成「人話」：先一句中文直接說連不上，再列幾句具體建議，
// 讓 UI 顯示「人話錯誤 + 重試」。

import Foundation
import Cod3ToolCore

/// 人話錯誤訊息：headline 先直接說連不上，suggestions 是具體建議。
struct ConnectionErrorInfo: Equatable {
    let headline: String
    let suggestions: [String]
}

enum ConnectionErrors {

    // MARK: - 建議清單（複用）

    /// 手機網路失敗的建議。
    static let networkSuggestions: [String] = [
        "檢查手機有沒有連上網路（Wi-Fi 或行動網路）",
        "切換另一組 Wi-Fi 或改用行動網路再試",
        "確認手機沒有開啟飛航模式"
    ]

    /// 中繼（relay）連不上的建議。
    static let relaySuggestions: [String] = [
        "檢查手機有沒有連上網路",
        "切換 Wi-Fi / 行動網路再試",
        "稍等幾秒後點「重試」"
    ]

    /// 電腦端離線 / 沒在跑的建議。
    static let computerSuggestions: [String] = [
        "檢查電腦有沒有開機、有沒有睡眠",
        "檢查電腦端的 Cod3Tool 有沒有在跑（系統匣有圖示）",
        "確認電腦端第一次啟動時，防火牆有按「允許」",
        "確認電腦端的網路有沒有連上"
    ]

    /// 配對碼錯誤或過期的建議。
    static let pairingCodeSuggestions: [String] = [
        "配對碼 5 分鐘就會過期，過期了請在電腦端重新產生一組再掃描",
        "確認配對碼沒有輸入錯、沒有多打或漏打數字",
        "電腦端重新產生配對碼後，重新掃描 QR 碼"
    ]

    // MARK: - 各情境的人話

    /// 配對碼錯誤（伺服器說碼不對）。
    static let pairingCodeWrong = ConnectionErrorInfo(
        headline: "配對碼不對，連不上電腦",
        suggestions: pairingCodeSuggestions
    )

    /// 配對碼過期（伺服器說碼已過期）。
    static let pairingCodeExpired = ConnectionErrorInfo(
        headline: "配對碼已經過期，連不上電腦",
        suggestions: pairingCodeSuggestions
    )

    /// 等配對回應等不到（電腦端沒在跑 / 離線）。
    static let pairingNoResponse = ConnectionErrorInfo(
        headline: "連不上電腦，等不到回應",
        suggestions: computerSuggestions + networkSuggestions
    )

    /// 電腦端協定版本太舊（DECISIONS.md §18）。
    static let computerTooOld = ConnectionErrorInfo(
        headline: "電腦端太舊，請更新電腦端",
        suggestions: [
            "請在電腦上重新安裝最新版的 Cod3Tool 電腦端",
            "電腦端可從主視窗或系統匣圖示的「檢查更新」下載新版",
            "更新完成後重新開啟電腦端再配對"
        ]
    )

    /// 訊號（signaling）連線失敗。
    static func signalingFailed(_ error: Error) -> ConnectionErrorInfo {
        if forURLError(error)?.isNetwork == true {
            return ConnectionErrorInfo(
                headline: "連不上中繼伺服器：手機網路有問題",
                suggestions: networkSuggestions
            )
        }
        return ConnectionErrorInfo(
            headline: "連不上中繼伺服器",
            suggestions: relaySuggestions
        )
    }

    /// 中繼（relay）連線失敗。
    static func relayFailed(_ error: Error, computerName: String) -> ConnectionErrorInfo {
        if let info = forURLError(error) {
            if info.isNetwork {
                return ConnectionErrorInfo(
                    headline: "連不上「\(computerName)」：手機網路有問題",
                    suggestions: networkSuggestions
                )
            }
            return ConnectionErrorInfo(
                headline: "連不上「\(computerName)」",
                suggestions: computerSuggestions + relaySuggestions
            )
        }
        return ConnectionErrorInfo(
            headline: "連不上「\(computerName)」",
            suggestions: computerSuggestions + relaySuggestions
        )
    }

    /// 已經連上、之後中繼斷掉的失敗（session 中斷線）。
    static func relayDropped(_ error: Error, computerName: String) -> ConnectionErrorInfo {
        if forURLError(error)?.isNetwork == true {
            return ConnectionErrorInfo(
                headline: "連線已中斷：「\(computerName)」，手機網路有問題",
                suggestions: networkSuggestions
            )
        }
        return ConnectionErrorInfo(
            headline: "連線已中斷：「\(computerName)」",
            suggestions: computerSuggestions + relaySuggestions
        )
    }

    /// 配對失敗結果（ConnectionManager.PairingResult）的人話。
    /// 伺服器 reason 字串見 Cod3ToolSignaling（rejected / code not found or
    /// expired / too many attempts / pairing timed out）。
    static func pairingResult(_ result: PairingResult) -> ConnectionErrorInfo {
        let reason = (result.reason ?? "").lowercased()
        if reason.contains("protocol incompatible") {
            return computerTooOld
        }
        if reason.contains("rejected") {
            return ConnectionErrorInfo(
                headline: "電腦端拒絕了配對，連不上",
                suggestions: ["請在電腦端重新允許配對", "確認電腦端的 Cod3Tool 有在跑"]
            )
        }
        if reason.contains("expired") || reason.contains("not found") {
            return pairingCodeExpired
        }
        if reason.contains("too many") {
            return ConnectionErrorInfo(
                headline: "嘗試次數過多，配對碼被鎖了",
                suggestions: ["請在電腦端重新產生一組配對碼", "重新掃描 QR 碼或輸入新碼再試"]
            )
        }
        if reason.contains("timed out") || reason.contains("timeout") {
            return pairingNoResponse
        }
        // 連不上訊號伺服器 / 其他原因：先說網路，再說電腦端。
        return ConnectionErrorInfo(
            headline: "配對失敗，連不上",
            suggestions: networkSuggestions + computerSuggestions
        )
    }

    // MARK: - URLError 分類

    private struct URLErrorInfo {
        let isNetwork: Bool
    }

    /// 把 URLError 分類：isNetwork = 手機本身網路問題；否則多半是對方（電腦端/中繼）問題。
    private static func forURLError(_ error: Error) -> URLErrorInfo? {
        guard let urlError = error as? URLError else { return nil }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return URLErrorInfo(isNetwork: true)
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .resourceUnavailable:
            return URLErrorInfo(isNetwork: false)
        default:
            return URLErrorInfo(isNetwork: false)
        }
    }
}
