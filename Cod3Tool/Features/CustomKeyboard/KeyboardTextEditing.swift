import Foundation

/// 鍵盤輸入直達編輯器的介面。
/// 按鍵事件直接走 UITextView 的 insertText / deleteBackward（UIKeyInput），
/// 不經 binding round-trip，避免每個按鍵觸發全檔重算。
public protocol KeyboardTextEditing: AnyObject {
    /// 目前文字（用於游標 clamp 與 planner 計算）
    var text: String { get }
    /// 目前游標位置（字元索引）
    var cursorLocation: Int { get }
    /// 在游標處插入文字
    func insertText(_ string: String)
    /// 刪除游標前一個字元
    func deleteBackward()
    /// 移動游標（deltaX：字元步進，deltaY：行步進；純 planner 用）
    func moveCursor(deltaX: Int, deltaY: Int)
}

/// 純 Foundation 的編輯 planner：把按鍵事件變成 (新文字, 新游標) 結果。
/// 不依賴 UIKit，可單元測試。
struct KeyboardEditPlanner {
    static func insert(text: String, cursor: Int, characters: String) -> (text: String, cursor: Int) {
        let clamped = max(0, min(cursor, text.count))
        let idx = text.index(text.startIndex, offsetBy: clamped)
        let new = text.inserting(characters, at: idx)
        return (new, clamped + characters.count)
    }

    static func deleteBackward(text: String, cursor: Int) -> (text: String, cursor: Int) {
        let clamped = max(0, min(cursor, text.count))
        guard clamped > 0 else { return (text, 0) }
        let idx = text.index(text.startIndex, offsetBy: clamped)
        let prev = text.index(before: idx)
        var new = text
        new.removeSubrange(prev..<idx)
        return (new, clamped - 1)
    }

    static func moveCursor(text: String, cursor: Int, deltaX: Int, deltaY: Int) -> Int {
        var clamped = max(0, min(cursor, text.count))
        if deltaX != 0 {
            clamped = max(0, min(clamped + deltaX, text.count))
        }
        guard deltaY != 0 else { return clamped }
        let lines = text.components(separatedBy: "\n")
        var offsets: [Int] = []
        var acc = 0
        for line in lines {
            offsets.append(acc)
            acc += line.count + 1
        }
        // Line containing the cursor; end of line i is offset[i] + len[i].
        var line = 0
        var col = clamped
        for (i, len) in lines.enumerated() {
            if clamped <= offsets[i] + len.count {
                line = i
                col = clamped - offsets[i]
                break
            }
        }
        let targetLine = max(0, min(line + deltaY, lines.count - 1))
        let targetCol = min(col, lines[targetLine].count)
        return offsets[targetLine] + targetCol
    }
}

extension String {
    /// 在指定 index 插入子串（純 Foundation）
    func inserting(_ substring: String, at index: Index) -> String {
        var copy = self
        copy.insert(contentsOf: substring, at: index)
        return copy
    }
}