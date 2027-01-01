// TabDragCoordinator.swift
// Routes tab drags between window tab bars (todo: 分頁列 UI — 橫式可拖到
// 另一個視窗的分頁列上移過去). Keeps a weak registry of live
// SessionMainWindowModels so a drop can tell whether the dragged tab came
// from the same window (reorder) or a different one (move across windows).

import Foundation

@MainActor
final class TabDragCoordinator {
    static let shared = TabDragCoordinator()
    private init() {}

    private final class WeakBox {
        weak var model: SessionMainWindowModel?
        init(_ model: SessionMainWindowModel) { self.model = model }
    }

    private var registry: [WeakBox] = []

    /// Called by each window model on init/deinit to stay routable.
    func register(_ model: SessionMainWindowModel) {
        registry.append(WeakBox(model))
    }

    func unregister(_ model: SessionMainWindowModel) {
        registry.removeAll { $0.model == nil || $0.model === model }
    }

    /// The live window model that currently holds the tab with `tabID`, or nil.
    func sourceModel(forTabID tabID: String) -> SessionMainWindowModel? {
        registry.compactMap { $0.model }.first { $0.hasTab(tabID) }
    }

    /// Handle a tab dropped onto `targetModel`'s tab bar, before the tab
    /// currently identified by `targetID` (nil = append at the end).
    /// Same window -> reorder; different window -> move the tab over.
    func handleDrop(tabID: String, targetModel: SessionMainWindowModel, targetID: String?, targetWindow: Int = 1) {
        guard let source = sourceModel(forTabID: tabID) else { return }
        if source === targetModel {
            // Same model: reorder and/or move across the two windows.
            targetModel.move(tabID: tabID, before: targetID, toWindow: targetWindow)
            if targetWindow == 2 { targetModel.showSecondWindow = true }
        } else if let tab = source.take(tabID: tabID) {
            targetModel.insert(tab, before: targetID, toWindow: targetWindow)
        }
    }
}