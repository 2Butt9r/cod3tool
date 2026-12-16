// SearchResultsView.swift
// Search results sheet (todo: 檔案搜尋): a search field plus a list of
// streamed results. Tapping a row opens the file in the main window (the
// agent's search root is the SFTP jail, so "/" + path is the SFTP path).

import SwiftUI

struct SearchResultsView: View {
    @ObservedObject var model: SearchViewModel
    var onOpenResult: (Cod3SearchResult) -> Void
    var onClose: () -> Void

    @State private var query = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                Divider()
                content
            }
            .navigationTitle("檔案搜尋")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉", action: onClose)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            TextField("搜尋檔案名稱或內容", text: $query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { model.search(query) }
            if model.isSearching {
                ProgressView()
            }
            Button {
                model.search(query)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.errorMessage {
            VStack(spacing: 8) {
                Spacer()
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
            }
        } else if model.results.isEmpty {
            ContentUnavailableView(
                "找不到結果",
                systemImage: "magnifyingglass",
                description: Text(model.isSearching ? "搜尋中…" : "試試其他關鍵字")
            )
        } else {
            List {
                ForEach(model.results) { result in
                    Button {
                        onOpenResult(result)
                    } label: {
                        row(result)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
        }
    }

    private func row(_ result: Cod3SearchResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: result.matchType == .name ? "doc" : "text.magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(result.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if result.matchType == .content {
                    Text("第 \(result.line) 行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text(result.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let lineContent = result.lineContent {
                Text(lineContent)
                    .font(.caption)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        }
        .padding(.vertical, 4)
    }
}