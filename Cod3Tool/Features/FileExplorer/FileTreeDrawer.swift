// FileTreeDrawer.swift
// The floating left file-tree drawer (todo: 檔案樹 UI). Shown as an overlay
// over the main window: it slides in from the left, dims the background, and
// is dismissed by tapping the dim or swiping left (never pushes the main
// window). Tapping a folder expands/collapses it; tapping a file opens it in
// the main window (rules.md §4.3). The bottom-left shows the settings button
// next to the current computer name.
// File operations (todo: 檔案操作): long-press a row (or the header for the
// root) for a context menu — 新增檔案 / 新增資料夾 (folders + root), 重新命名,
// 刪除 (with a confirmation dialog). No small buttons next to rows. Rename is
// same-directory only; cross-directory move is Phase 8.

import SwiftUI

struct FileTreeDrawer: View {
    @ObservedObject var vm: FileTreeViewModel
    let hostName: String
    let rootName: String
    var onOpenFile: (RemoteFile) -> Void
    var onSettings: () -> Void

    /// Target of the create-file / create-folder sheet.
    private struct CreateTarget: Identifiable {
        let id = UUID()
        let parent: String
        let isDirectory: Bool
    }

    @State private var creating: CreateTarget?
    @State private var renameTarget: RemoteFile?
    @State private var deleteTarget: RemoteFile?
    private struct MoveCopyTarget: Identifiable {
        let id = UUID()
        let file: RemoteFile
        let isCopy: Bool
    }
    @State private var moveCopyTarget: MoveCopyTarget?
    @State private var actionError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            tree
            Divider()
            bottomBar
        }
        .background(.background)
        .sheet(item: $creating) { target in
            NameEntrySheet(
                title: target.isDirectory ? "新增資料夾" : "新增檔案",
                placeholder: target.isDirectory ? "資料夾名稱" : "檔案名稱",
                confirmLabel: "建立"
            ) { name in
                creating = nil
                Task {
                    do {
                        if target.isDirectory {
                            try await vm.createDirectory(in: target.parent, named: name)
                        } else {
                            try await vm.createFile(in: target.parent, named: name)
                        }
                    } catch {
                        actionError = FileTreeViewModel.chineseError(error)
                    }
                }
            }
        }
        .sheet(item: $renameTarget) { file in
            NameEntrySheet(
                title: "重新命名",
                placeholder: "新名稱",
                confirmLabel: "改名",
                initialName: file.name
            ) { name in
                renameTarget = nil
                Task {
                    do {
                        try await vm.rename(file, to: name)
                    } catch {
                        actionError = FileTreeViewModel.chineseError(error)
                    }
                }
            }
        }
        .confirmationDialog(
            deleteTarget.map { "確定要刪除「\($0.name)」嗎？" } ?? "",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("刪除", role: .destructive) {
                guard let file = deleteTarget else { return }
                deleteTarget = nil
                Task {
                    do {
                        try await vm.delete(file)
                    } catch {
                        actionError = FileTreeViewModel.chineseError(error)
                    }
                }
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        }
        .sheet(item: $moveCopyTarget) { target in
            DestinationPickerSheet(vm: vm, file: target.file, isCopy: target.isCopy) { dest in
                moveCopyTarget = nil
                Task {
                    do {
                        if target.isCopy {
                            try await vm.copy(target.file, toDirectory: dest)
                        } else {
                            try await vm.move(target.file, toDirectory: dest)
                        }
                    } catch {
                        actionError = (error as? LocalizedError)?.errorDescription
                            ?? FileTreeViewModel.chineseError(error)
                    }
                }
            }
        }
        .alert("操作失敗", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("好", role: .cancel) { }
        } message: {
            Text(actionError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.blue)
            Text(rootName)
                .font(.headline)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        // Long-press the header to create entries in the root folder.
        .contextMenu {
            Button("新增檔案") { creating = CreateTarget(parent: vm.rootPath, isDirectory: false) }
            Button("新增資料夾") { creating = CreateTarget(parent: vm.rootPath, isDirectory: true) }
        }
    }

    @ViewBuilder
    private var tree: some View {
        if let message = vm.rootError {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重新整理") { vm.reloadRoot() }
                    .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.isRootLoading && vm.rows.isEmpty {
            ProgressView("載入中…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("這個資料夾是空的")
                    .foregroundStyle(.secondary)
                Text("長按上方資料夾名稱可以新增檔案")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(vm.rows) { row in
                        rowView(row)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: FileTreeViewModel.Row) -> some View {
        switch row.content {
        case .node(let file):
            nodeRow(file, depth: row.depth)
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("載入中…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(row.depth) * 16 + 28)
            .padding(.vertical, 6)
        case .error(let message):
            // A sub-directory failed to load (權限不足 / 目錄不存在 / SFTP 斷線).
            // Tapping the row refreshes it (重新整理).
            Button {
                vm.reload(path: String(row.id.dropFirst("error:".count)))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, CGFloat(row.depth) * 16 + 28)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重新整理：\(message)")
        case .empty:
            Text("（空）")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, CGFloat(row.depth) * 16 + 28)
                .padding(.vertical, 6)
        }
    }

    private func nodeRow(_ file: RemoteFile, depth: Int) -> some View {
        Button {
            if file.isDirectory {
                vm.toggle(file)
            } else {
                onOpenFile(file)
            }
        } label: {
            HStack(spacing: 6) {
                if file.isDirectory {
                    Image(systemName: vm.expandedPaths.contains(file.path) ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }
                Image(systemName: FileIcons.symbol(for: file))
                    .foregroundStyle(FileIcons.color(for: file))
                    .frame(width: 18)
                Text(file.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 16)
            .frame(minHeight: 44)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.isDirectory ? "資料夾 \(file.name)" : file.name)
        .accessibilityHint(file.isDirectory ? "點兩下展開或收合，長按更多操作" : "點兩下開啟，長按更多操作")
        // Long-press a row for file operations (no small buttons next to rows).
        .contextMenu {
            if file.isDirectory {
                Button("新增檔案") { creating = CreateTarget(parent: file.path, isDirectory: false) }
                Button("新增資料夾") { creating = CreateTarget(parent: file.path, isDirectory: true) }
                Divider()
            }
            Button("重新命名") { renameTarget = file }
            Button("移動到…") { moveCopyTarget = MoveCopyTarget(file: file, isCopy: false) }
            Button("複製到…") { moveCopyTarget = MoveCopyTarget(file: file, isCopy: true) }
            Button("刪除", role: .destructive) { deleteTarget = file }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button {
                onSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("設定")
            Text(hostName)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// Move/copy destination picker (Phase 8): navigate folders from the
/// workspace root (never above it), confirm into the current folder.
private struct DestinationPickerSheet: View {
    @ObservedObject var vm: FileTreeViewModel
    let file: RemoteFile
    let isCopy: Bool
    var onPick: (String) -> Void

    @State private var current: String = ""
    @State private var folders: [RemoteFile] = []
    @State private var loading = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack { ProgressView(); Text("載入中…") }
                }
                ForEach(folders) { folder in
                    Button {
                        current = folder.path
                        load()
                    } label: {
                        Label(folder.name, systemImage: "folder")
                    }
                }
                if !loading && folders.isEmpty {
                    Text("這個資料夾裡沒有子資料夾")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(isCopy ? "複製到" : "移動到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCopy ? "複製到這裡" : "移動到這裡") { onPick(current) }
                }
                if current != vm.rootPath {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("上一層") {
                            current = FileTreeViewModel.parentPath(of: current)
                            load()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                Text(current)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
            .onAppear {
                if current.isEmpty { current = vm.rootPath }
                load()
            }
        }
    }

    private func load() {
        loading = true
        Task {
            folders = (try? await vm.directories(in: current)) ?? []
            loading = false
        }
    }
}

/// A small sheet that asks for a file / folder name (create or rename).
/// The confirm button is disabled until the name is usable.
private struct NameEntrySheet: View {
    let title: String
    let placeholder: String
    let confirmLabel: String
    var initialName: String = ""
    var onSubmit: (String) -> Void

    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(title: String, placeholder: String, confirmLabel: String,
         initialName: String = "", onSubmit: @escaping (String) -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.confirmLabel = confirmLabel
        self.initialName = initialName
        self._name = State(initialValue: initialName)
        self.onSubmit = onSubmit
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(submit)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmLabel, action: submit)
                        .disabled(!FileTreeViewModel.isValidNewName(name))
                }
            }
        }
    }

    private func submit() {
        guard FileTreeViewModel.isValidNewName(name) else { return }
        onSubmit(name.trimmingCharacters(in: .whitespaces))
    }
}
