// PreviewTabContent.swift
// Preview tab body (todo: Phase 6 預覽器): Markdown/HTML in the sandboxed
// WebView, images in ImagePreviewView, other files as read-only plain text
// (over-limit preview). Loading and error states are Chinese and offer a
// refresh button (todo: 預覽錯誤).

import SwiftUI

struct PreviewTabContent: View {
    @ObservedObject var store: PreviewStore
    let tab: OpenFileTab
    @State private var webError: String?

    var body: some View {
        let state = store.state(for: tab)
        return Group {
            if state.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("載入預覽中…")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 48)
            } else if let error = state.errorMessage {
                errorView(error)
            } else {
                content(state)
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    webError = nil
                    store.reload(tab: tab)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重新整理預覽")
            }
        }
        .alert(
            "預覽錯誤",
            isPresented: Binding(
                get: { webError != nil },
                set: { if !$0 { webError = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(webError ?? "")
        }
    }

    @ViewBuilder
    private func content(_ state: PreviewTabState) -> some View {
        switch state.kind {
        case .markdown:
            PreviewWebView(
                html: PreviewEngine.wrapDocument(
                    bodyHTML: PreviewEngine.markdownToHTML(state.text),
                    title: tab.name,
                    allowExternalResources: PreviewSettingsStore.loadAllowExternalResources()
                ),
                filePath: tab.path,
                sftp: store.fileClient,
                allowExternalResources: PreviewSettingsStore.loadAllowExternalResources(),
                onLoadError: { webError = $0 }
            )
        case .html:
            PreviewWebView(
                html: state.text,
                filePath: tab.path,
                sftp: store.fileClient,
                allowExternalResources: PreviewSettingsStore.loadAllowExternalResources(),
                onLoadError: { webError = $0 }
            )
        case .image:
            if let data = state.imageData {
                ImagePreviewView(data: data, name: tab.name)
            } else {
                errorView("圖片載入失敗：沒有讀到圖片資料，請點重新整理。")
            }
        case .text:
            ScrollView([.vertical, .horizontal]) {
                Text(state.text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Button("重新整理") {
                store.reload(tab: tab)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
