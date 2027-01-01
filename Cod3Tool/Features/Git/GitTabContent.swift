// GitTabContent.swift
// Phase 7 Git screen (todo: Git 畫面 / push-pull / 未登入引導).
// Simple status card + branch list + per-file commit selection.
// Changed files start ALL UNSELECTED; the user ticks files one by
// one or taps 全選. Commit asks for confirmation with the message
// and file list first — never one-tap commit everything.
//
// GitHub Actions (Butter 2027-01-02): device-flow login is configured;
// the Actions section lists runs, triggers workflow_dispatch, shows
// logs, and cancels runs via GitHubActionsService. Signed-out state
// shows guidance to Settings instead of an error.

import SwiftUI

@MainActor
final class GitViewModel: ObservableObject {
    @Published private(set) var status: GitStatus?
    @Published private(set) var branches: [GitBranch] = []
    @Published private(set) var isRepo = true
    @Published private(set) var isBusy = false
    @Published var selectedPaths: Set<String> = []
    @Published var commitMessage = ""
    @Published var notice: String?
    @Published var errorMessage: String?

    private let service: GitService
    private let actions = GitHubActionsService(
        tokenProvider: { GitHubDeviceFlow.storedToken() })
    private var loadedOnce = false

    // MARK: GitHub Actions state
    @Published private(set) var actionRuns: [GitHubWorkflowRun] = []
    @Published private(set) var workflows: [GitHubWorkflow] = []
    @Published private(set) var actionsLoaded = false
    @Published var actionLog: String?
    var isGitHubSignedIn: Bool { GitHubDeviceFlow.storedToken() != nil }

    init(service: GitService) {
        self.service = service
    }

    func loadIfNeeded() {
        guard !loadedOnce else { return }
        loadedOnce = true
        refresh()
    }

    func refresh() {
        run {
            let status = try await self.service.status()
            self.status = status
            self.isRepo = status != nil
            if status != nil {
                self.branches = try await self.service.branches()
                // Drop selections for files that no longer changed.
                let current = Set(status?.changes.map(\.path) ?? [])
                self.selectedPaths.formIntersection(current)
            } else {
                self.branches = []
                self.selectedPaths = []
            }
        }
    }

    func toggle(_ path: String) {
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
    }

    func selectAll() {
        selectedPaths = Set(status?.changes.map(\.path) ?? [])
    }

    func selectNone() {
        selectedPaths = []
    }

    var canCommit: Bool {
        !isBusy && !selectedPaths.isEmpty
            && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func commit() {
        let paths = (status?.changes.map(\.path) ?? []).filter { selectedPaths.contains($0) }
        let message = commitMessage
        run {
            try await self.service.commit(paths: paths, message: message)
            self.commitMessage = ""
            self.selectedPaths = []
            self.notice = "已 commit \(paths.count) 個檔案"
            await self.reload()
        }
    }

    func switchBranch(_ name: String) {
        run {
            try await self.service.switchBranch(name)
            self.selectedPaths = []
            self.notice = "已切換到分支 \(name)"
            await self.reload()
        }
    }

    func push() { sync { try await self.service.push() } }
    func pull() { sync { try await self.service.pull() } }
    func fetch() { sync { try await self.service.fetch() } }

    private func sync(_ operation: @escaping () async throws -> GitSyncOutcome) {
        run {
            let outcome = try await operation()
            if outcome.succeeded {
                self.notice = outcome.message
            } else {
                self.errorMessage = outcome.message
            }
            await self.reload()
        }
    }

    func loadActions() {
        guard isGitHubSignedIn else { actionsLoaded = true; return }
        run {
            guard let remote = try await self.service.remoteURL(),
                  let target = GitHubActionsService.ownerRepo(fromRemoteURL: remote)
            else { throw GitHubActionsError.notGitHubRepo }
            self.actionRuns = try await self.actions.listRuns(
                owner: target.owner, repo: target.repo)
            self.workflows = (try? await self.actions.listWorkflows(
                owner: target.owner, repo: target.repo)) ?? []
            self.actionsLoaded = true
        }
    }

    func dispatchWorkflow(_ workflow: GitHubWorkflow) {
        run {
            guard let remote = try await self.service.remoteURL(),
                  let target = GitHubActionsService.ownerRepo(fromRemoteURL: remote)
            else { throw GitHubActionsError.notGitHubRepo }
            try await self.actions.dispatch(
                owner: target.owner, repo: target.repo,
                workflowID: workflow.id,
                ref: self.status?.branch ?? "master")
            self.notice = "已觸發 \(workflow.name)，稍等一下重新整理看 run"
        }
    }

    func cancelRun(_ runItem: GitHubWorkflowRun) {
        run {
            guard let remote = try await self.service.remoteURL(),
                  let target = GitHubActionsService.ownerRepo(fromRemoteURL: remote)
            else { throw GitHubActionsError.notGitHubRepo }
            try await self.actions.cancel(
                owner: target.owner, repo: target.repo, runID: runItem.id)
            self.notice = "已送出取消 run #\(runItem.id)"
            self.actionRuns = try await self.actions.listRuns(
                owner: target.owner, repo: target.repo)
        }
    }

    func showLog(_ runItem: GitHubWorkflowRun) {
        run {
            guard let remote = try await self.service.remoteURL(),
                  let target = GitHubActionsService.ownerRepo(fromRemoteURL: remote)
            else { throw GitHubActionsError.notGitHubRepo }
            self.actionLog = try await self.actions.log(
                owner: target.owner, repo: target.repo, runID: runItem.id)
        }
    }

    private func reload() async {
        if let status = try? await service.status() {
            self.status = status
            self.isRepo = status != nil
            if status != nil {
                self.branches = (try? await service.branches()) ?? branches
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        Task { @MainActor in
            do {
                try await work()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            isBusy = false
        }
    }
}

struct GitTabContent: View {
    @ObservedObject var model: GitViewModel
    @State private var confirmingCommit = false

    var body: some View {
        List {
            if !model.isRepo {
                Section {
                    Label("這個資料夾不是 git repo", systemImage: "arrow.triangle.branch")
                    Text("在電腦上對這個資料夾執行 git init 後，重新整理即可使用 Git 功能。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                statusSection
                branchSection
                changesSection
                commitSection
                syncSection
            }
            actionsSection
        }
        .overlay {
            if model.isBusy {
                ProgressView()
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("重新整理 Git 狀態")
            }
        }
        .alert("提示", isPresented: Binding(
            get: { model.notice != nil },
            set: { if !$0 { model.notice = nil } }
        )) {
            Button("好", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .alert("Git 錯誤", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog(
            "確認 commit",
            isPresented: $confirmingCommit,
            titleVisibility: .visible
        ) {
            Button("Commit \(model.selectedPaths.count) 個檔案") {
                model.commit()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("訊息：\(model.commitMessage)\n檔案：\(model.selectedPaths.sorted().joined(separator: "、"))")
        }
        .onAppear { model.loadIfNeeded() }
    }

    private var statusSection: some View {
        Section("狀態") {
            if let status = model.status {
                LabeledContent("分支", value: status.branch ?? "（detached HEAD）")
                if let upstream = status.upstream {
                    LabeledContent("遠端", value: upstream)
                }
                if status.ahead > 0 || status.behind > 0 {
                    LabeledContent(
                        "與遠端差距",
                        value: "領先 \(status.ahead)・落後 \(status.behind)"
                    )
                }
                LabeledContent("未 commit 檔案", value: "\(status.changedCount)")
            } else {
                Text("讀取中…").foregroundStyle(.secondary)
            }
        }
    }

    private var branchSection: some View {
        Section("分支") {
            if model.branches.isEmpty {
                Text("沒有本地分支").foregroundStyle(.secondary)
            }
            ForEach(model.branches) { branch in
                Button {
                    model.switchBranch(branch.name)
                } label: {
                    HStack {
                        Text(branch.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if branch.isCurrent {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .disabled(branch.isCurrent || model.isBusy)
                .accessibilityLabel(branch.isCurrent
                    ? "目前分支 \(branch.name)"
                    : "切換到分支 \(branch.name)")
            }
            if let status = model.status, !status.isClean {
                Text("有未 commit 的變更時不能切換分支，請先 commit。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var changesSection: some View {
        Section {
            if let status = model.status, status.changes.isEmpty {
                Text("沒有未 commit 的變更").foregroundStyle(.secondary)
            }
            ForEach(model.status?.changes ?? []) { change in
                Button {
                    model.toggle(change.path)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: model.selectedPaths.contains(change.path)
                            ? "checkmark.square.fill" : "square")
                            .foregroundStyle(model.selectedPaths.contains(change.path)
                                ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.path)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text(change.statusLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .accessibilityLabel("\(change.path)，\(change.statusLabel)，"
                    + (model.selectedPaths.contains(change.path) ? "已選取" : "未選取"))
            }
        } header: {
            HStack {
                Text("異動檔案（已選 \(model.selectedPaths.count)）")
                Spacer()
                Button("全選") { model.selectAll() }
                    .font(.footnote)
                Button("全不選") { model.selectNone() }
                    .font(.footnote)
            }
        }
    }

    private var commitSection: some View {
        Section("Commit") {
            TextField("commit 訊息", text: $model.commitMessage, axis: .vertical)
                .lineLimit(1...3)
            Button("Commit 已選檔案") {
                confirmingCommit = true
            }
            .disabled(!model.canCommit)
        }
    }

    private var syncSection: some View {
        Section("同步") {
            Button {
                model.pull()
            } label: {
                Label("Pull", systemImage: "arrow.down.circle")
            }
            .disabled(model.isBusy)
            Button {
                model.push()
            } label: {
                Label("Push", systemImage: "arrow.up.circle")
            }
            .disabled(model.isBusy)
            // 簡潔檢查（144）：Pull/Push 是每天用的，Fetch 收進「...」。
            Menu {
                Button {
                    model.fetch()
                } label: {
                    Label("Fetch", systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                Label("更多同步動作", systemImage: "ellipsis.circle")
            }
            .disabled(model.isBusy)
        }
    }

    /// GitHub Actions: runs list / trigger / log / cancel when signed
    /// in; guidance to Settings when signed out (not an error).
    private var actionsSection: some View {
        Section("GitHub Actions") {
            if !model.isGitHubSignedIn {
                Label("尚未登入 GitHub", systemImage: "person.crop.circle.badge.questionmark")
                Text("在「設定」用裝置碼登入 GitHub 後，可以在這裡看 workflow runs 狀態與 log、觸發與取消 run。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button {
                        model.loadActions()
                    } label: {
                        Label(model.actionsLoaded ? "重新整理 runs" : "載入 runs",
                              systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isBusy)
                    Spacer()
                    if !model.workflows.isEmpty {
                        Menu {
                            ForEach(model.workflows) { workflow in
                                Button(workflow.name) {
                                    model.dispatchWorkflow(workflow)
                                }
                            }
                        } label: {
                            Label("觸發 workflow", systemImage: "play.circle")
                        }
                        .disabled(model.isBusy)
                    }
                }
                if model.actionsLoaded && model.actionRuns.isEmpty {
                    Text("目前沒有 workflow runs").foregroundStyle(.secondary)
                }
                ForEach(model.actionRuns) { runItem in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: runIcon(runItem))
                                .foregroundStyle(runColor(runItem))
                            Text(runItem.name ?? "workflow")
                                .lineLimit(1)
                            Spacer()
                            Text(runItem.statusLabel)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let branch = runItem.headBranch {
                            Text(branch)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 16) {
                            Button("看 log") { model.showLog(runItem) }
                                .font(.footnote)
                            if runItem.status == "in_progress" || runItem.status == "queued" {
                                Button("取消 run", role: .destructive) {
                                    model.cancelRun(runItem)
                                }
                                .font(.footnote)
                            }
                        }
                        .disabled(model.isBusy)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { model.actionLog != nil },
            set: { if !$0 { model.actionLog = nil } }
        )) {
            NavigationStack {
                ScrollView {
                    Text(model.actionLog ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle("Run log")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("關閉") { model.actionLog = nil }
                    }
                }
            }
        }
        .onAppear {
            if model.isGitHubSignedIn && !model.actionsLoaded {
                model.loadActions()
            }
        }
    }

    private func runIcon(_ runItem: GitHubWorkflowRun) -> String {
        switch (runItem.status, runItem.conclusion) {
        case ("completed", "success"): return "checkmark.circle.fill"
        case ("completed", "failure"): return "xmark.circle.fill"
        case ("completed", "cancelled"): return "minus.circle.fill"
        case ("in_progress", _): return "arrow.triangle.2.circlepath.circle"
        default: return "clock.circle"
        }
    }

    private func runColor(_ runItem: GitHubWorkflowRun) -> Color {
        switch (runItem.status, runItem.conclusion) {
        case ("completed", "success"): return .green
        case ("completed", "failure"): return .red
        case ("in_progress", _): return .orange
        default: return .secondary
        }
    }
}
