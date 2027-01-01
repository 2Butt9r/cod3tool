// PairingScreen.swift
// The "新增電腦" (Add Computer) pairing screen (todo: iPhone 配對流程 2/3).
//
// Two ways to get the 6-digit pairing code:
//   1. Scan the QR code shown by the desktop agent
//      (`cod3tool://pair?code=...&host=...`).
//   2. Type the 6-digit code by hand.
//
// On submit the screen opens the signaling channel via `ConnectionManager`,
// sends a `pairingRequest`, and shows "等電腦那邊按允許" while waiting. On
// success it saves the pairing token (via `PairingTokenStore`); on rejection /
// expiry it shows a Chinese headline + concrete suggestions (via
// `ConnectionErrors.pairingResult`) with a retry button.
// path (just re-enter or re-scan).

import SwiftUI
import AVFoundation
import Cod3ToolCore

/// The UI state of a pairing attempt.
private enum PairingPhase {
    case idle
    case waiting
    case success(PairingResult)
    case failure(ConnectionErrorInfo)
}

struct PairingScreen: View {
    @Environment(\.dismiss) private var dismiss

    @State private var phase: PairingPhase = .idle
    @State private var code: String = ""
    @State private var showScanner = false
    @State private var cameraDenied = false

    private let phoneId = PhoneIdentity.deviceId
    private let store = PairingTokenStore()
    private let pairedHosts = PairedHostStore()

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                header
                inputSection
                statusSection
                Spacer()
            }
            .padding()
            .navigationTitle("新增電腦")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRCodeScanner(onScan: handleScanned)
                    .ignoresSafeArea()
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        Text("掃描電腦端顯示的 QR 碼，或手動輸入 6 位配對碼。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private var inputSection: some View {
        switch phase {
        case .idle, .failure:
            inputControls
        case .waiting, .success:
            EmptyView()
        }
    }

    private var inputControls: some View {
        VStack(spacing: 16) {
            Button {
                presentScanner()
            } label: {
                Label("掃描 QR 碼", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(cameraDenied)

            if cameraDenied {
                Text("需要相機權限才能掃描 QR 碼，請到「設定」開啟。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Divider()
                .frame(width: 120)

            TextField("手動輸入 6 位碼", text: $code)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title2.monospaced())
                .onChange(of: code) { _, newValue in
                    code = String(newValue.filter(\.isNumber).prefix(6))
                }

            Button {
                startPairing()
            } label: {
                Text("配對")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!Pairing.isValidCode(code))
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .waiting:
            VStack(spacing: 12) {
                ProgressView()
                Text("等電腦那邊按允許…")
                    .font(.headline)
            }
        case .success(let result):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.green)
                Text("配對成功")
                    .font(.headline)
                if let id = result.computerDeviceId, !id.isEmpty {
                    Text("電腦：\(id)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .failure(let info):
            VStack(spacing: 12) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.red)
                Text(info.headline)
                    .font(.headline)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(info.suggestions.enumerated()), id: \.offset) { _, suggestion in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•")
                                .foregroundStyle(.secondary)
                            Text(suggestion)
                                .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                Button {
                    startPairing()
                } label: {
                    Label("重試", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Actions

    private func presentScanner() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showScanner = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        showScanner = true
                    } else {
                        cameraDenied = true
                    }
                }
            }
        default:
            cameraDenied = true
        }
    }

    private func handleScanned(_ payload: String) {
        showScanner = false
        guard let info = Pairing.parseQRPayload(payload) else {
            phase = .failure(ConnectionErrorInfo(
                headline: "QR 碼格式不正確，連不上",
                suggestions: ["請重新掃描電腦端顯示的 QR 碼", "或手動輸入 6 位配對碼再試"]
            ))
            return
        }
        code = info.code
        // QR 指紋 pinning（DECISIONS §19）：先記下憑證指紋，這次配對
        // 連線就只認這張憑證。
        if let fp = info.certFingerprint {
            CertPinStore().save(fp)
        }
        startPairing()
    }

    private func startPairing() {
        guard Pairing.isValidCode(code) else { return }
        phase = .waiting
        Task { @MainActor in
            let manager = ConnectionManager(
                signalingURL: Cod3ToolEndpoint.signalingURL,
                phoneId: phoneId,
                certPin: CertPinStore().pin
            )
            let result = await manager.pair(code: code)
            if result.ok {
                store.save(result, phoneId: phoneId)
                // Also record the host in the paired-computer list (3/3),
                // with its relay token so the list can connect on tap.
                if let id = result.computerDeviceId, !id.isEmpty,
                   let token = result.pairingToken {
                    pairedHosts.upsert(Host(id: id, name: id), token: token)
                }
                phase = .success(result)
            } else {
                phase = .failure(ConnectionErrors.pairingResult(result))
            }
        }
    }
}

#Preview {
    PairingScreen()
}