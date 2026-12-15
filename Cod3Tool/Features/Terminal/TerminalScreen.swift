//
//  TerminalScreen.swift
//  Cod3Tool
//
//  Spike 3 (Terminal): minimal SwiftUI screen showing a terminal emulator
//  connected to an SSH shell. Hardcoded local connection for POC testing.
//

import SwiftUI
import Cod3ToolSSH
import Cod3ToolCore

/// A minimal terminal screen for Spike 3. Connects to a local SSH agent
/// (127.0.0.1:2222) and displays an interactive shell via `TerminalView`.
public struct TerminalScreen: View {
    @State private var session: TerminalSession?
    @State private var statusText: String = ""
    @State private var isConnecting: Bool = false
    @State private var errorMessage: String?

    // Hardcoded test connection (Spike 3 — local Windows agent)
    private static let host = "127.0.0.1"
    private static let port: UInt16 = 2222
    private static let user = "cod3"
    private static let keyPath = "/tmp/cod3tool-test-key.pem"

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            if let session {
                TerminalView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
        }
        .background(Color.black)
    }

    // MARK: - Subviews

    private var topBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(isConnecting ? Color.yellow : (session != nil ? .green : .red))
                .frame(width: 10, height: 10)
            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button(session != nil ? "Disconnect" : "Connect") {
                session != nil ? disconnect() : connect()
            }
            .buttonStyle(.bordered)
            .disabled(isConnecting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Tap Connect to start a terminal session")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func connect() {
        isConnecting = true
        errorMessage = nil
        statusText = "Connecting..."
        Task {
            do {
                let transport = TCPTransport(
                    endpoint: TCPEndpoint(host: Self.host, port: Self.port)
                )
                let keyPEM = try String(contentsOfFile: Self.keyPath, encoding: .utf8)
                let credentials = SSHCredentials(
                    username: Self.user,
                    privateKeyPEM: keyPEM
                )
                let newSession = try TerminalSession(
                    transport: transport,
                    credentials: credentials
                )
                try await newSession.connect()
                await MainActor.run {
                    self.session = newSession
                    self.statusText = "Connected"
                    self.isConnecting = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = "Connection failed: \(error.localizedDescription)"
                    self.statusText = "Disconnected"
                    self.isConnecting = false
                }
            }
        }
    }

    private func disconnect() {
        Task {
            await session?.disconnect()
            await MainActor.run {
                self.session = nil
                self.statusText = "Disconnected"
            }
        }
    }
}

#Preview {
    TerminalScreen()
}
