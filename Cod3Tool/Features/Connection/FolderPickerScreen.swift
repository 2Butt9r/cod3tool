// FolderPickerScreen.swift
// The workspace folder picker shown right after connecting (todo: 主畫面流程
// 2/2). SFTP directory browsing + recently opened folders table. No ".."
// row and no disk roots: the top of the list is the SFTP root, which is the
// agent's workspace jail.

import SwiftUI
import Cod3ToolSSH

struct FolderPickerScreen: View {
    @ObservedObject var vm: FolderPickerViewModel
    let hostName: String

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("選擇資料夾")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let message = vm.errorMessage, vm.folders.isEmpty {
            errorView(message)
        } else {
            List {
                Section {
                    if vm.isLoading && vm.folders.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    } else if vm.folders.isEmpty {
                        Text("（空的資料夾）")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(vm.folders, id: \.name) { folder in
                            Button {
                                vm.enter(folder)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(.blue)
                                    Text(folder.name)
                                    Spacer()
                                }
                            }
                        }
                    }
                } header: {
                    Text("目前位置 \(vm.currentPath)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if !vm.recents.isEmpty {
                    Section("上次開啟") {
                        ForEach(vm.recents, id: \.self) { path in
                            Button {
                                vm.openRecent(path)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    Text(path)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    vm.removeRecent(path)
                                } label: {
                                    Label("移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    vm.openCurrent()
                } label: {
                    Text("開啟「\(displayName(for: vm.currentPath))」")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(vm.isLoading || vm.errorMessage != nil)
                .padding()
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("重試") { vm.loadCurrent() }
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func displayName(for path: String) -> String {
        if path == "/" { return "根目錄" }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return trimmed
    }
}
