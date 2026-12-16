// AdvancedSettingsScreen.swift
// Settings → Advanced. Hosts the manual SSH fallback (host / port / account)
// input. This is an advanced feature and is intentionally NOT part of the
// default pairing/connection flow (rules.md §4.5: 藏在設定 → 進階裡，不在主流程).

import SwiftUI

struct AdvancedSettingsScreen: View {
    @State private var host: String = ""
    @State private var portText: String = ""
    @State private var account: String = ""
    @State private var savedMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("Host（IP 或主機名稱）", text: $host)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Port", text: $portText)
                    .keyboardType(.numberPad)
                TextField("帳號", text: $account)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("手動 SSH 連線")
            } footer: {
                Text("進階備援：直接輸入 host / port / 帳號，跳過預設的配對流程。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("儲存") {
                    save()
                }
            }

            if let savedMessage {
                Section {
                    Text(savedMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("進階")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
    }

    private func load() {
        let s = ManualSSHSettingsStore.load()
        host = s.host
        account = s.account
        portText = s.port == 22 ? "" : String(s.port)
    }

    private func save() {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        let trimmedAccount = account.trimmingCharacters(in: .whitespaces)
        let port = Int(portText.trimmingCharacters(in: .whitespaces)) ?? 22
        let settings = ManualSSHSettings(host: trimmedHost, port: port, account: trimmedAccount)
        ManualSSHSettingsStore.save(settings)
        savedMessage = settings.isComplete
            ? "已儲存手動 SSH 設定"
            : "已儲存（host 與帳號為必填）"
    }
}

#Preview {
    NavigationStack {
        AdvancedSettingsScreen()
    }
}