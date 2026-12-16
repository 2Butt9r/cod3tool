// SettingsScreen.swift
// Settings entry point (todo: 主畫面流程 1/2 — 主畫面「設定按鍵」).
//
// The full settings content (rules.md §4.5: 外觀 / 視窗 / 鍵盤 / 預覽 /
// 連線與帳號 / 進階) is a separate todo item; this screen is the entry
// point for now and shows the planned sections as placeholders.

import SwiftUI

struct SettingsScreen: View {
    var body: some View {
        NavigationStack {
            Form {
                Section("外觀") {
                    Text("主題與字型設定稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("視窗") {
                    Text("編輯器 / 終端機字體大小稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("鍵盤") {
                    Text("按鍵震動開 / 關稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("預覽") {
                    Text("檔案大小上限與外部資源設定稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("連線與帳號") {
                    Text("GitHub 登入與已配對電腦管理稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("進階") {
                    NavigationLink {
                        AdvancedSettingsScreen()
                    } label: {
                        Label("手動 SSH 連線", systemImage: "terminal")
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

#Preview {
    SettingsScreen()
}
